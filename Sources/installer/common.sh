#!/bin/bash
# Shared helpers for the L450 installer scripts (copied into each component's scripts folder).
# Runs as root from Installer.
L450="/Library/Application Support/L450"
STAMP=$(date +%Y%m%d-%H%M%S)

# logged-in GUI user (empty at the login window)
console_user() {
	local u; u=$(stat -f%Su /dev/console 2>/dev/null)
	[ -n "$u" ] && [ "$u" != root ] && [ "$u" != loginwindow ] && echo "$u"
}

# Nothing is deleted: files go to a folder in the logged-in user's Trash (or /Users/Shared when
# nobody is logged in). trash <path> [<trash folder name>]
trash() {
	local p="$1" name="${2:-L450-removed-$STAMP}" u dest
	[ -e "$p" ] || [ -L "$p" ] || return 0
	u=$(console_user)
	if [ -n "$u" ]; then dest="/Users/$u/.Trash/$name"; else dest="/Users/Shared/$name"; fi
	mkdir -p "$dest" && mv "$p" "$dest/$(basename "$p")" 2>/dev/null || mv "$p" "$dest/$(basename "$p")-$RANDOM"
	[ -n "$u" ] && chown -R "$u" "$dest" 2>/dev/null
	echo "moved to $dest: $p"
}

# every local user with a home folder: "name uid home"
each_user() {
	local h u
	for h in /Users/*; do
		[ -d "$h/Library" ] || continue
		u=$(stat -f%Su "$h"); [ "$u" = root ] && continue
		echo "$u $(id -u "$u" 2>/dev/null) $h"
	done
}

# per-user agent from the zip releases (l450-muteled in ~/Library), replaced by the system-wide
# l450-agent; each file into that user's own Trash
remove_old_user_agent() {
	local u uid h la bin
	each_user | while read -r u uid h; do
		la="$h/Library/LaunchAgents/local.l450.muteled.plist"; bin="$h/Library/Application Support/L450/l450-muteled"
		[ -e "$la" ] || [ -e "$bin" ] || continue
		[ -n "$uid" ] && launchctl bootout "gui/$uid/local.l450.muteled" 2>/dev/null
		mkdir -p "$h/.Trash/L450-removed-$STAMP"
		for f in "$la" "$bin"; do [ -e "$f" ] && mv "$f" "$h/.Trash/L450-removed-$STAMP/" && echo "old agent of $u moved to Trash: $f"; done
		chown -R "$u" "$h/.Trash/L450-removed-$STAMP" 2>/dev/null
		rmdir "$h/Library/Application Support/L450" 2>/dev/null
	done
}

# audio daemon from the zip releases (l450-codec), replaced by ALC292ComboJack.kext in the EFI
remove_old_audio_daemon() {
	local p=/Library/LaunchDaemons/local.l450.audioshutdown.plist
	[ -e "$p" ] || [ -e "$L450/l450-codec" ] || return 0
	launchctl bootout system/local.l450.audioshutdown 2>/dev/null
	trash "$p"; trash "$L450/l450-codec"; trash "$L450/alc-verb"
	echo "old audio daemon removed (ALC292ComboJack.kext does its work now)"
}
