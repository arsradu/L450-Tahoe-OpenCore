#!/bin/bash
# Builds L450-PostInstall.pkg and L450-Uninstall.pkg (unsigned) from the sources next to this folder:
#   ../l450-agent/main.swift   ../btwatch/{l450-btwatch.sh,local.l450.btwatch.plist}
#   ../oclp-guard/{oclp-guard.sh,com.l450.oclp-guard.plist}
# Needs the Xcode command line tools (swiftc, pkgbuild, productbuild).
# Usage: bash build-pkg.sh [output folder]    (default: ../../PostInstall)
set -e
cd "$(dirname "$0")"
S=..; OUT="${1:-../../PostInstall}"; VER=1.0
W="${TMPDIR:-/tmp}/l450-pkg.$$"; rm -rf "$W"; mkdir -p "$W/comp"
trap 'rm -rf "$W"' EXIT
# Payloads go only into /Library/Application Support/L450 (so Installer never touches the modes of
# system folders); the launchd plists are copied from L450/launchd by the postinstall scripts.
stage() {   # stage <component> : empty payload root (= the L450 folder)
	mkdir -p "$W/$1/launchd"; chmod 755 "$W/$1" "$W/$1/launchd"
}
scripts() { # scripts <component> : its scripts + common.sh
	mkdir -p "$W/s-$1"; cp scripts/$1/* common.sh "$W/s-$1/"; chmod 755 "$W/s-$1"/*
}
build() {   # build <component> [--nopayload]
	local args=(--identifier "com.l450.pkg.$1" --version "$VER" --scripts "$W/s-$1")
	if [ "${2:-}" = --nopayload ]; then args+=(--nopayload)
	else args+=(--root "$W/$1" --ownership recommended --install-location "/Library/Application Support/L450"); fi
	pkgbuild "${args[@]}" "$W/comp/$1.pkg" >/dev/null
	echo "  $1.pkg"
}

echo "building components:"
# core: uninstall.sh + common.sh
stage core; rmdir "$W/core/launchd"; install -m 755 uninstall.sh common.sh "$W/core/"; scripts core; build core
# agent
stage agent
xcrun swiftc -O -target x86_64-apple-macos12 -o "$W/agent/l450-agent" "$S/l450-agent/main.swift"
codesign -f -s - "$W/agent/l450-agent" 2>/dev/null; chmod 755 "$W/agent/l450-agent"
install -m 644 payload-src/local.l450.agent.plist "$W/agent/launchd/"
scripts agent; build agent
# btwatch
stage btwatch
install -m 755 "$S/btwatch/l450-btwatch.sh" "$W/btwatch/"
install -m 644 "$S/btwatch/local.l450.btwatch.plist" "$W/btwatch/launchd/"
scripts btwatch; build btwatch
# oclp-guard
stage oclpguard
install -m 755 "$S/oclp-guard/oclp-guard.sh" "$W/oclpguard/"
install -m 644 "$S/oclp-guard/com.l450.oclp-guard.plist" "$W/oclpguard/launchd/"
scripts oclpguard; build oclpguard
# uninstall (no payload)
scripts uninstall; cp uninstall.sh "$W/s-uninstall/"; build uninstall --nopayload

mkdir -p "$OUT"
productbuild --distribution distribution.xml --resources resources --package-path "$W/comp" "$OUT/L450-PostInstall.pkg" >/dev/null
productbuild --distribution uninstall-distribution.xml --resources resources --package-path "$W/comp" "$OUT/L450-Uninstall.pkg" >/dev/null
echo "built (unsigned):"
for p in L450-PostInstall.pkg L450-Uninstall.pkg; do echo "  $OUT/$p  $(md5 -q "$OUT/$p")"; done
