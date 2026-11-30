#!/bin/bash
# Removes everything the L450 post-install package (and the older zip releases) installed in macOS:
#   l450-agent (and the older per-user l450-muteled), Bluetooth watchdog, OCLP guard, the old audio
#   daemon, their logs and state. The EFI (kexts, config.plist) is not touched.
# Nothing is deleted: everything goes to a folder "L450-uninstalled-<date>" in the logged-in user's
# Trash (/Users/Shared when nobody is logged in).
# Run:  sudo bash "/Library/Application Support/L450/uninstall.sh"   (or open L450-Uninstall.pkg)
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
. "$(dirname "$0")/common.sh" || { echo "common.sh missing next to $0"; exit 1; }
NAME="L450-uninstalled-$STAMP"

each_user | while read -r u uid h; do
	[ -n "$uid" ] && launchctl bootout "gui/$uid/local.l450.agent" 2>/dev/null
done
remove_old_user_agent
for l in local.l450.btwatch com.l450.oclp-guard local.l450.audioshutdown; do
	launchctl bootout "system/$l" 2>/dev/null
done

for f in /Library/LaunchAgents/local.l450.agent.plist \
         /Library/LaunchDaemons/local.l450.btwatch.plist \
         /Library/LaunchDaemons/com.l450.oclp-guard.plist \
         /Library/LaunchDaemons/local.l450.audioshutdown.plist \
         /var/db/l450-oclp-guard.state /var/db/l450-oclp-guard.done /var/db/l450-oclp-guard.disable /var/db/l450-oclp-guard-backups \
         /var/log/l450-btwatch.log /Library/Logs/L450-oclp-guard.log /var/log/l450-audio-shutdown.log \
         /tmp/l450-agent.log /tmp/l450-muteled.log; do
	trash "$f" "$NAME"
done
# last, as this script itself lives in there
trash "$L450" "$NAME"

for r in $(pkgutil --pkgs | grep '^com\.l450\.pkg\.'); do
	pkgutil --forget "$r" >/dev/null && echo "receipt removed: $r"
done
echo "L450 post-install components removed. The EFI was not changed."
exit 0
