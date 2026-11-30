#!/bin/bash
# L450 OCLP guard - runs as root at every boot (LaunchDaemon com.l450.oclp-guard).
# Re-applies the OCLP root patches after a macOS update, including "Modern Wireless", which OCLP only
# offers while the Intel 7265 is spoofed as BCM4360 (DeviceProperties PciRoot(0x0)/Pci(0x1C,0x2)/Pci(0x0,0x0)).
#
#   patched for this build, spoof off        -> nothing
#   patched, booted with spoof on            -> spoof off, reboot (Wi-Fi does not work with the spoof on)
#   NOT patched, spoof off                   -> spoof on, reboot
#   NOT patched, booted with spoof on        -> OCLP --patch_sys_vol, spoof off, reboot
#
# Safety: at most 3 attempts per macOS build (then: spoof off, stop). 90 s delay before acting.
# Every restart is announced to the logged-in user: Restart Now / Remind Me in 30 Min / I'll Restart
# Later (no automatic restart, continues at the next boot); without an answer
# it restarts after 2 minutes (and at once when nobody is logged in).
# Disable:  sudo touch /var/db/l450-oclp-guard.disable     Log: /Library/Logs/L450-oclp-guard.log
# Test:     sudo "/Library/Application Support/L450/oclp-guard.sh" --dry-run

DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
LOG=/Library/Logs/L450-oclp-guard.log
STATE=/var/db/l450-oclp-guard.state
DONE=/var/db/l450-oclp-guard.done       # patch sets of the last successful patch, shown once at the end
DISABLE=/var/db/l450-oclp-guard.disable
BK=/var/db/l450-oclp-guard-backups
OCLP="/Library/Application Support/Dortania/OpenCore-Patcher.app/Contents/MacOS/OpenCore-Patcher"
REC=/System/Library/CoreServices/OpenCore-Legacy-Patcher.plist
K='PciRoot(0x0)/Pci(0x1C,0x2)/Pci(0x0,0x0)'
PB=/usr/libexec/PlistBuddy
MAX=3

if [ $DRY -eq 0 ]; then exec >>"$LOG" 2>&1; fi
log() { echo "$(date '+%F %T') $*"; }
act() { if [ $DRY -eq 1 ]; then log "DRY-RUN would: $*"; else log "do: $*"; "$@"; fi; }

[ -e "$DISABLE" ] && { log "disabled ($DISABLE exists), exiting"; exit 0; }
[ $DRY -eq 0 ] && sleep 90

BUILD=$(sw_vers -buildVersion)

patched() {
  [ -f "$REC" ] || return 1
  plutil -extract "OS Version" raw -o - "$REC" 2>/dev/null | grep -q "($BUILD)" || return 1
  plutil -extract "Modern Wireless Common" xml1 -o /dev/null "$REC" 2>/dev/null || return 1
  plutil -extract "Intel Broadwell" xml1 -o /dev/null "$REC" 2>/dev/null || return 1
}
# unmount the EFI partition again on exit, but only if this script mounted it
EFI_MOUNTED_BY_US=0
trap '[ "$EFI_MOUNTED_BY_US" = 1 ] && { sync; diskutil unmount disk0s1 >/dev/null 2>&1; }' EXIT
spoof_booted() { ioreg -rlc IOPCIDevice -w0 | grep -q 'pci14e4,43a0'; }

efi_config() {
  mp() { diskutil info disk0s1 | sed -n 's/^ *Mount Point: *//p'; }
  if [ -z "$(mp)" ]; then diskutil mount disk0s1 >/dev/null && EFI_MOUNTED_BY_US=1; fi
  C="$(mp)/EFI/OC/config.plist"; [ -f "$C" ]
}
# spoof_cfg on|off : rename the DeviceProperties Add/Delete keys ("#" prefix = disabled)
spoof_cfg() {
  efi_config || { log "ERROR: config.plist not found"; return 1; }
  local src dst sec n=0
  if [ "$1" = on ]; then src="#$K"; dst="$K"; else src="$K"; dst="#$K"; fi
  mkdir -p "$BK"; cp "$C" "$BK/config-$(date +%Y%m%d-%H%M%S).plist"
  for sec in Add Delete; do
    if $PB -c "Print :DeviceProperties:$sec:$src" "$C" >/dev/null 2>&1 && ! $PB -c "Print :DeviceProperties:$sec:$dst" "$C" >/dev/null 2>&1; then
      $PB -c "Copy :DeviceProperties:$sec:$src :DeviceProperties:$sec:$dst" -c "Delete :DeviceProperties:$sec:$src" "$C" && n=$((n+1))
    fi
  done
  plutil -lint "$C" >/dev/null || { log "ERROR: config.plist invalid after edit, restoring backup"; cp "$(ls -t "$BK"/config-*.plist | head -1)" "$C"; return 1; }
  log "spoof $1 in config ($n section(s) changed)"
}
spoof_cfg_is_on() { efi_config && $PB -c "Print :DeviceProperties:Add:$K" "$C" >/dev/null 2>&1; }

attempts() { local b n; [ -f "$STATE" ] && read -r b n < "$STATE"; [ "$b" = "$BUILD" ] && echo "${n:-0}" || echo 0; }
bump() { [ $DRY -eq 1 ] || echo "$BUILD $(( $(attempts) + 1 ))" > "$STATE"; }
# ---- messages to the logged-in user (nothing is shown at the login window: then it just goes on) ----
ASK_TIMEOUT=120     # seconds without an answer -> restart anyway
POSTPONE=1800       # "Remind Me in 30 Min" asks again after this many seconds
console_user() { local u; u=$(stat -f%Su /dev/console 2>/dev/null); [ -n "$u" ] && [ "$u" != root ] && [ "$u" != loginwindow ] && echo "$u"; }
as_user() { local u uid; u=$(console_user) || return 1; uid=$(id -u "$u"); launchctl asuser "$uid" sudo -u "$u" "$@"; }
# notify "text" : information window with an OK button, shown in the background (the guard does not
# wait for it); it closes itself after 15 min or when the next message / restart prompt comes
# (the final "Done" window stays until OK).
# (2026-11-27: osascript notification banners never appeared on Sequoia, so the user saw nothing.)
NOTIFY_PID=""
bullets() { sed 's/^/• /' | awk 'BEGIN { ORS = "\\n" } 1'; }   # lines -> "• a\n• b\n" (AppleScript newlines)
notify_close() { pkill -f "L450 OCLP guard.*with icon note" 2>/dev/null; NOTIFY_PID=""; }
notify() {   # notify "text" [stay] : "stay" = no timeout, open until OK (the final "Done" window)
  [ $DRY -eq 1 ] && { log "DRY-RUN would show: $1"; return 0; }
  notify_close
  console_user >/dev/null || return 0
  local t=" giving up after 900"; [ "${2:-}" = stay ] && t=""
  as_user /usr/bin/osascript -e "display dialog \"$1\" with title \"L450 OCLP guard\" buttons {\"OK\"} default button \"OK\" with icon note$t" >/dev/null 2>&1 &
  NOTIFY_PID=$!
  log "shown: $1"
}
# reboot_now "why" : asks the logged-in user (Restart Now / Remind Me in 30 Min / I'll Restart Later, restart anyway after
# ASK_TIMEOUT s without an answer); with nobody logged in it restarts at once.
reboot_now() {
  notify_close
  local why="$1" ans
  while :; do
    if [ $DRY -eq 1 ]; then log "DRY-RUN would ask: $why"; break; fi
    console_user >/dev/null || { log "nobody logged in - restarting"; break; }
    ans=$(as_user /usr/bin/osascript -e "display dialog \"$why

Save your work. If you do nothing, the Mac restarts automatically in $((ASK_TIMEOUT / 60)) minutes.\" with title \"L450 OCLP guard\" buttons {\"I'll Restart Later\", \"Remind Me in 30 Min\", \"Restart Now\"} default button \"Restart Now\" with icon caution giving up after $ASK_TIMEOUT" 2>&1)
    case "$ans" in
      *"Remind Me"*) log "user postponed the restart by $((POSTPONE / 60)) min"; sleep $POSTPONE ;;
      *"Restart Later"*) log "user will restart later - no automatic restart; the guard continues at the next boot"; return 0 ;;
      *"gave up:true"*) log "no answer in ${ASK_TIMEOUT}s - restarting"; break ;;
      *"Restart Now"*) log "user chose Restart Now"; break ;;
      *) log "dialog failed ($ans) - restarting in 1 min"; act /sbin/shutdown -r +1 "L450 OCLP guard: $why"; return ;;
    esac
  done
  act /sbin/shutdown -r now
}

log "boot check: build $BUILD, patched=$(patched && echo yes || echo no), spoof booted=$(spoof_booted && echo yes || echo no), attempts=$(attempts)"

if patched; then
  [ $DRY -eq 0 ] && rm -f "$STATE"
  # Booted without the spoof = the config has it off (OpenCore applies the config at every boot), so the
  # EFI is not mounted just to check it (2026-11-27: that mount at every boot, 90 s after login, also
  # pulled the EFI from under a deploy script that was using it).
  if spoof_booted; then act spoof_cfg off && reboot_now "Step 3 of 3 - almost done\n\nThe OCLP root patches are in place. One more restart turns the Wi-Fi spoof off (Wi-Fi does not work until then)."
  else
    log "all good, nothing to do"
    # end of a patch routine: say so once, with the patch sets OCLP applied
    if [ -s "$DONE" ]; then
      # at the login window nobody would see it: wait up to 30 min for a login
      if [ $DRY -eq 0 ]; then for _ in $(seq 1 360); do console_user >/dev/null && break; sleep 5; done; fi
      notify "Done - macOS $(sw_vers -productVersion) ($BUILD) is patched\n\nGraphics acceleration and Wi-Fi are back. Patch sets applied by OCLP:\n$(bullets < "$DONE")" stay
      [ $DRY -eq 0 ] && rm -f "$DONE"
    fi
  fi
  exit 0
fi

if [ "$(attempts)" -ge $MAX ]; then
  log "gave up after $MAX attempts for $BUILD - turning spoof off, no reboot. Patch manually."
  spoof_cfg_is_on && act spoof_cfg off
  exit 1
fi
# OCLP's own post-update prompt opens at login while the patches are missing; wait for it to be
# closed (up to 10 min) instead of giving up for this boot (2026-11-27: the prompt was still open
# 90 s after login and the guard did nothing until the next boot).
if pgrep -f "OpenCore-Patcher" >/dev/null; then
  log "OpenCore-Patcher is open (its own patch prompt?) - waiting up to 10 min for it to close"
  notify "Waiting for OpenCore Legacy Patcher\n\nThe OpenCore Legacy Patcher window is open. Close it (Cancel): the L450 guard applies the root patches itself, including Wi-Fi, and continues as soon as the window is closed."
  for _ in $(seq 1 120); do pgrep -f "OpenCore-Patcher" >/dev/null || break; sleep 5; done
  pgrep -f "OpenCore-Patcher" >/dev/null && { log "OpenCore-Patcher still open after 10 min, leaving it alone"; exit 0; }
  log "OpenCore-Patcher closed, continuing"
  if patched; then
    log "patched in the meantime"
    spoof_booted && act spoof_cfg off && reboot_now "Step 3 of 3 - almost done\n\nThe OCLP root patches are in place. One more restart turns the Wi-Fi spoof off (Wi-Fi does not work until then)."
    exit 0
  fi
fi

bump
if spoof_booted; then
  log "running OCLP root patch"
  notify "Step 2 of 3 - applying the patches\n\nApplying the OCLP root patches (a few minutes). Wi-Fi is off until step 3. Please wait for the restart prompt."
  # Success = OCLP's own result: its patch record is written to the new system snapshot, which
  # only becomes the booted one after the restart, so patched() still says "no" here
  # (2026-11-27: a successful patch was reported as FAILED and the restart prompt never came).
  ok=0
  if [ $DRY -eq 1 ]; then log "DRY-RUN would: $OCLP --patch_sys_vol"; ok=1
  else out=$("$OCLP" --patch_sys_vol 2>&1); rc=$?; echo "$out"
       [ $rc -eq 0 ] && echo "$out" | grep -q "Patching complete" && ok=1
       log "OCLP exit code $rc"
       # patch sets for the windows ("- Installing Patchset: Modern Wireless Common")
       SETS=$(echo "$out" | sed -n 's/.*Installing Patchset: *//p' | sort -u)
       [ $ok -eq 1 ] && [ -n "$SETS" ] && echo "$SETS" > "$DONE"; fi
  if [ $ok -eq 1 ]; then log "root patch OK: $(echo "$SETS" | paste -sd, - | sed 's/,/, /g')"
       act spoof_cfg off && reboot_now "Step 3 of 3 - patches applied\n\nPatch sets applied by OCLP:\n$(echo "${SETS:-(see the log)}" | bullets)\n\nThe Mac must restart to finish: graphics acceleration and Wi-Fi come back after it."
  else log "root patch FAILED (see OCLP log in ~/Library/Logs/Dortania); spoof stays on, will retry next boot"
       notify "Step 2 of 3 - the root patch failed\n\nOCLP could not apply the patches; the guard tries again at the next boot (at most $MAX times per macOS build). Details: /Library/Logs/L450-oclp-guard.log"; fi
else
  act spoof_cfg on && reboot_now "Step 1 of 3 - after the macOS update\n\nThe OCLP root patches (graphics, Wi-Fi) are missing. The Mac restarts now with the Wi-Fi card spoofed, applies the patches, and restarts once more (two restarts in the next minutes)."
fi
