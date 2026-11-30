#!/bin/bash
# Builds ALC292ComboJack.kext (x86_64 Lilu plugin) with MacKernelSDK + the Lilu 1.7.2 DEBUG SDK
# (headers + plugin_start.cpp from Lilu.kext/Contents/Resources).
#   LILU=<Lilu.kext>  SDKDIR=<MacKernelSDK>  bash build.sh
set -e
cd "$(dirname "$0")"
# LILU = a Lilu.kext DEBUG build (it carries the SDK in Contents/Resources), SDKDIR = a clone of
# acidanthera/MacKernelSDK. Output: ALC292ComboJack.kext in this folder (ad-hoc signed).
: "${LILU:?set LILU=<path to Lilu.kext (DEBUG)>}"; : "${SDKDIR:?set SDKDIR=<path to MacKernelSDK>}"
VER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" Info.plist)
F=(-arch x86_64 -mkernel -fno-builtin -fno-common -nostdinc -mmacosx-version-min=11.0
   -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT
   -DPRODUCT_NAME=ALC292ComboJack -DMODULE_VERSION="$VER"
   -I"$SDKDIR/Headers" -I"$LILU/Contents/Resources" -O2 -Wall -Wno-unused-parameter -Wno-deprecated)
O=build; rm -rf $O; mkdir -p $O
xcrun clang "${F[@]}" -c ALC292ComboJack_info.c -o $O/info.o
xcrun clang++ "${F[@]}" -fapple-kext -std=gnu++17 -fno-rtti -fno-exceptions -c ALC292ComboJack.cpp -o $O/main.o
xcrun clang++ "${F[@]}" -fapple-kext -std=gnu++17 -fno-rtti -fno-exceptions -c "$LILU/Contents/Resources/Library/plugin_start.cpp" -o $O/plugin_start.o
xcrun clang++ -arch x86_64 -mkernel -nostdlib -mmacosx-version-min=11.0 -Xlinker -kext -Xlinker -no_warn_inits \
  -L"$SDKDIR/Library/universal" $O/info.o $O/main.o $O/plugin_start.o -lkmodc++ -lkmod -lcc_kext -o $O/ALC292ComboJack 2>&1 | grep -v "was built for newer" || true
rm -rf ALC292ComboJack.kext; mkdir -p ALC292ComboJack.kext/Contents/MacOS
cp Info.plist ALC292ComboJack.kext/Contents/; cp $O/ALC292ComboJack ALC292ComboJack.kext/Contents/MacOS/
rm -rf $O
plutil -lint ALC292ComboJack.kext/Contents/Info.plist
codesign -f -s - ALC292ComboJack.kext 2>/dev/null || true
echo "built ALC292ComboJack.kext $VER  md5 $(md5 -q ALC292ComboJack.kext/Contents/MacOS/ALC292ComboJack)"
