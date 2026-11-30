#!/bin/bash
# Usage (on the Mac itself): bash reset-adi.sh list|reset|restore    (asks for your password)
# Apple Account sign-in fails on Tahoe with -22410 while the same machine signs in fine on Sequoia.
# Since ~18 Nov 2026 Apple checks that the device id sent at sign-in belongs to the machine that made
# the anisette (ADI) data. The ADI/FairPlay provisioning lives in /var/db/fpsd (owner _fpsd), last
# changed 17 Nov. reset: moves its contents to a root-only backup folder and restarts adid + akd, so
# macOS provisions the machine again at the next sign-in (needs Internet). FairPlay content (Music /
# TV purchases) may need re-authorising afterwards.
# restore: puts the newest backup back.
set -e
MODE="${1:-list}"; case "$MODE" in list|reset|restore) ;; *) echo "usage: $0 list|reset|restore"; exit 1;; esac
D=/var/db/fpsd
if [ "$MODE" = list ]; then sudo ls -laTR "$D" | head -40; exit 0; fi
if [ "$MODE" = restore ]; then
  B=$(sudo sh -c 'ls -dt /var/db/fpsd-backup-* | head -1'); [ -n "$B" ] || { echo "no backup"; exit 1; }
  echo "restoring $B"; sudo mv "$D" "$D.replaced-$(date +%s)"; sudo cp -Rp "$B" "$D"
else
  B=/var/db/fpsd-backup-$(date +%Y%m%d-%H%M%S)
  sudo mv "$D" "$B"; echo "moved $D to $B (root only; restore puts it back)"
  sudo mkdir "$D"; sudo chown _fpsd:_fpsd "$D"; sudo chmod 750 "$D"
fi
sudo launchctl kickstart -k system/com.apple.adid
killall akd 2>/dev/null || true
sudo ls -la "$D"; echo "done - now try the Apple Account sign-in again"
