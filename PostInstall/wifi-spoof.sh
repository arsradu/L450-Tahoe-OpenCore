#!/bin/bash
# Usage (on the L450 itself): bash wifi-spoof.sh status|on|off
# Toggles the BCM4360 DeviceProperties spoof for the Intel 7265 at PciRoot(0x0)/Pci(0x1C,0x2)/Pci(0x0,0x0)
# so OCLP offers the "Modern Wireless" root patch. "Disabled" = key prefixed with '#' (OpenCore ignores it).
#   on:  "#PciRoot(...)"  -> "PciRoot(...)"   (in DeviceProperties Add and Delete)
#   off: "PciRoot(...)"   -> "#PciRoot(...)"
# Flow: on -> reboot -> OCLP Post-Install Root Patch (Modern Wireless) -> off -> reboot.
# Uses only PlistBuddy (no Python: a fresh macOS has none without the Command Line Tools).
set -e
MODE="${1:-status}"; case "$MODE" in status|on|off) ;; *) echo "usage: $0 status|on|off"; exit 1;; esac
mp() { diskutil info disk0s1 | sed -n 's/^ *Mount Point: *//p'; }
[ -n "$(mp)" ] || sudo diskutil mount disk0s1 >/dev/null
C="$(mp)/EFI/OC/config.plist"; [ -f "$C" ] || { echo "config.plist not found"; exit 1; }
PB=/usr/libexec/PlistBuddy; K="PciRoot(0x0)/Pci(0x1C,0x2)/Pci(0x0,0x0)"
has() { $PB -c "Print :DeviceProperties:$1:$2" "$3" >/dev/null 2>&1; }
for sec in Add Delete; do
  if has $sec "$K" "$C"; then echo "$sec: '$K' (spoof ON)"; elif has $sec "#$K" "$C"; then echo "$sec: '#$K' (spoof off)"; else echo "$sec: (none)"; fi
done
[ "$MODE" = status ] && exit 0
if [ "$MODE" = on ]; then SRC="#$K"; DST="$K"; else SRC="$K"; DST="#$K"; fi
B=~/efi-backup-$(date +%Y%m%d-%H%M%S); mkdir -p "$B"; cp "$C" "$B/"; echo "backup: $B/config.plist"
T=$(mktemp); cp "$C" "$T"; changed=0
for sec in Add Delete; do
  if has $sec "$SRC" "$T" && ! has $sec "$DST" "$T"; then
    $PB -c "Copy :DeviceProperties:$sec:$SRC :DeviceProperties:$sec:$DST" -c "Delete :DeviceProperties:$sec:$SRC" "$T"
    echo "$sec: '$SRC' -> '$DST'"; changed=$((changed+1))
  fi
done
if [ "$changed" = 0 ]; then echo "nothing to change - config left as is"; rm -f "$T"; exit 1; fi
plutil -lint "$T" >/dev/null && sudo cp "$T" "$C"; rm -f "$T"
plutil -lint "$C"
echo "spoof $(echo $MODE | tr a-z A-Z) ($changed section(s)); reboot for it to take effect"
