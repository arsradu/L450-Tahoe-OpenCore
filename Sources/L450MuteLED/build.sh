#!/bin/bash
# Builds L450MuteLED.kext (x86_64) with the Xcode SDK kernel headers.
set -e
cd "$(dirname "$0")"
SDK=$(xcrun --sdk macosx --show-sdk-path)
KH=$SDK/System/Library/Frameworks/Kernel.framework/Headers
F=(-arch x86_64 -mkernel -fno-builtin -fno-common -nostdinc -mmacosx-version-min=11.0
   -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -I"$KH" -isysroot "$SDK" -O2 -Wall -Wno-unused-parameter)
xcrun clang "${F[@]}" -c L450MuteLED_info.c -o info.o
xcrun clang++ "${F[@]}" -fapple-kext -std=gnu++17 -fno-rtti -fno-exceptions -c L450MuteLED.cpp -o main.o
xcrun clang++ -arch x86_64 -mkernel -nostdlib -mmacosx-version-min=11.0 -Xlinker -kext -Xlinker -no_warn_inits info.o main.o -lkmodc++ -lkmod -lcc_kext -o L450MuteLED 2>&1 | grep -v "was built for newer" || true
rm -rf L450MuteLED.kext; mkdir -p L450MuteLED.kext/Contents/MacOS
cp Info.plist L450MuteLED.kext/Contents/; cp L450MuteLED L450MuteLED.kext/Contents/MacOS/
rm -f info.o main.o L450MuteLED
plutil -lint L450MuteLED.kext/Contents/Info.plist
kmutil libraries -p L450MuteLED.kext --undef-symbols 2>&1 | grep -oE ": [a-z.A-Z]+ \([0-9.]+\)" | sort | uniq -c
