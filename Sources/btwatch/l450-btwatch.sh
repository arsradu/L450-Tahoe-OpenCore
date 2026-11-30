#!/bin/bash
# L450 Bluetooth watchdog (root LaunchDaemon local.l450.btwatch).
# After sleep the Intel BT USB device loses power, re-enumerates and gets fresh firmware. Sometimes
# bluetoothd keeps its pre-sleep session and does not notice the reset: every HCI command then fails
# ("OI_HCIIfc_SendHciCommand failed", thousands per minute) and nothing connects until Bluetooth is
# switched off/on. This watches for that burst and restarts bluetoothd (same effect as off/on).
# Cost: one filtered `log stream` (idle unless bluetoothd logs that error).
THRESH=40        # failures ...
WINDOW=10        # ... within this many seconds
COOLDOWN=120     # at most one restart per this many seconds
LOG=/var/log/l450-btwatch.log
say() { echo "$(date '+%F %T') $*" >> "$LOG"; }
# Only for the Intel Bluetooth controller (IntelBluetoothFirmware); with a Broadcom/Apple card stay idle
# (no exit, so launchd KeepAlive does not respawn it every 30 s).
if ! /usr/sbin/ioreg -r -c IntelBluetoothFirmware -d1 2>/dev/null | grep -q IntelBluetoothFirmware; then
  say "no Intel Bluetooth (IntelBluetoothFirmware) - idle"
  while :; do sleep 86400; done
fi
say "started (Intel Bluetooth found)"
last=-$COOLDOWN; wstart=0; count=0
# 2026-11-26: `log stream` into a pipe delivered the lines in batches ~20 s late, so btwatch acted
# on errors of a bluetoothd that macOS had already restarted and killed the fresh one. Now:
#  - script(1) gives log stream a pseudo-terminal, so every line arrives at once;
#  - only errors from the bluetoothd that is running now count (the pid is in each line).
#  - (later the same day) the burst is 300-500 lines/s; `echo | sed` per line put btwatch 2-3 min
#    behind and a pure-bash loop still ~35 s, so awk counts and bash only acts.
# awk does the counting (buffered reads, ~100k lines/s); bash only sees one line per burst.
# awk prints "<bluetoothd pid> <time of the failure that hit the threshold>".
/usr/bin/script -q /dev/null /usr/bin/log stream --style compact \
  --predicate 'process == "bluetoothd" AND eventMessage CONTAINS "OI_HCIIfc_SendHciCommand failed"' 2>/dev/null |
/usr/bin/awk -v T=$THRESH -v W=$WINDOW '
/SendHciCommand failed/ {
  pid = ""; if (match($0, /bluetoothd\[[0-9]+:/)) pid = substr($0, RSTART + 11, RLENGTH - 12)
  split(substr($2, 1, 8), t, ":"); sec = t[1] * 3600 + t[2] * 60 + t[3]
  if (pid != wpid || sec - ws > W || sec < ws) { ws = sec; c = 0; wpid = pid }
  if (++c == T) { print pid, substr($2, 1, 12); fflush() }
}' |
while read -r lpid ts; do
  now=$SECONDS
  [ $((now - last)) -ge $COOLDOWN ] || continue
  cur=$(/usr/bin/pgrep -x bluetoothd | head -1)
  [ -n "$lpid" ] && [ "$lpid" != "$cur" ] && continue   # errors of an earlier bluetoothd, already restarted
  say "HCI stuck ($THRESH failures in ${WINDOW}s, bluetoothd $cur, threshold hit at $ts) - restarting bluetoothd"
  /bin/launchctl kickstart -k system/com.apple.bluetoothd >> "$LOG" 2>&1
  last=$now
done
say "log stream ended"
