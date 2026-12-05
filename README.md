# ThinkPad L450 – macOS Tahoe (26.x) with OpenCore + OCLP

Working EFI for the Lenovo ThinkPad L450 (Broadwell i5-5200U, Intel HD 5500, Intel 7265 Wi-Fi/BT,
Realtek ALC292, Synaptics touchpad + TrackPoint), tested on **macOS 26.7.3 (25G342)** with
**OpenCore 1.0.8** and **OpenCore Legacy Patcher 3.0.0** root patches. SMBIOS: **MacBookPro12,1**.
The same EFI also boots macOS Sequoia.

## What works
- Graphics acceleration (HD 5500, via OCLP root patch), camera, brightness, battery, Fn keys
- Audio with a **custom AppleALC layout 45**: speakers, headphones, **internal microphone**, headset
  microphone (Apple EarPods and other 4-pole headsets), automatic switching (see "Audio")
- Wi-Fi (AirportItlwm, Ventura variant, + IO80211FamilyLegacy/IOSkywalk via OCLP Modern Wireless)
- Bluetooth (IntelBluetoothFirmware), including Bluetooth audio (see the Intel limitations below)
- Ethernet (IntelMausi), SD card reader (RealtekCardReader + RealtekCardReaderFriend)
- **Touchpad over SMBus (VoodooRMI)**: multi-touch gestures, three-finger drag, TrackPoint and
  touchpad buttons, all working after sleep. The pad is small (97 x 53 mm): if the pointer feels
  slow, raise Tracking speed in System Settings > Trackpad (a value around the middle works well)
- **Sleep/wake with the lid**; Fn keys, touchpad, Wi-Fi and Bluetooth keep working after wake
- CPU power management (native, SSDT-PLUG); the CPU package reaches **PC6** when idle
- F1 mute LED follows the macOS mute state
- VGA output works (tested). Mini DisplayPort: not tested. The L450 has no HDMI port.

## Before the first boot
1. **Generate your own SMBIOS.** `PlatformInfo > Generic` has empty `SystemSerialNumber`, `MLB`,
   `SystemUUID` and `ROM`. Generate them for MacBookPro12,1 (e.g. GenSMBIOS or OCAuxiliaryTools).
   Never reuse someone else's. `UpdateSMBIOSMode` is `Custom` (with `Kernel > Quirks >
   CustomSMBIOSGuid`): only macOS sees the Mac SMBIOS, other systems keep the original Lenovo one.
   Keep it that way if you dual-boot Windows: with `Create`, Windows also sees a MacBook Pro and the
   Intel Wi-Fi driver fails to start the card (Device Manager: Code 10).
2. `USBMap.kext` is mapped for the L450; it should fit as is.
3. Built for **OpenCore 1.0.8**; `ocvalidate` 1.0.8 reports no issues. If you use another OpenCore
   version, update OpenCore.efi, BOOTx64.efi and the drivers together and re-run `ocvalidate`.
4. The OpenCore picker hides auxiliary entries: press **Space** to see Reset NVRAM, Toggle SIP and
   OpenShell. Reset NVRAM uses `--preserve-boot`, so a BIOS boot entry for OpenCore survives the reset.
   `EFI/BOOT/BOOTx64.efi` is the OpenCore one; if you dual-boot Windows, keep Windows' own
   `EFI/BOOT/BOOTx64.efi` and add a BIOS boot entry for `EFI/OC/OpenCore.efi` instead.

## After installing macOS
`PostInstall/` has:
- **`L450-PostInstall.pkg`**: installer for the macOS helpers below (l450-agent, Intel Bluetooth
  watchdog, OCLP guard). Each one is described on the installer's selection screen; pick what you want.
- **`L450-Uninstall.pkg`**: removes all of them again.
- `wifi-spoof.sh` (OCLP root patching, step 1) and `reset-adi.sh` (see "Apple Account").

Sources of everything (kexts, agent, scripts, the installer and its build script) are in `Sources/`.

**The packages are not signed.** After downloading, macOS refuses to open them the first time:
click **Done**, then open System Settings › Privacy & Security, scroll down to the message about
`L450-PostInstall.pkg` and click **Open Anyway** (and again for `L450-Uninstall.pkg` when you use it).
Or, in Terminal: `xattr -d com.apple.quarantine L450-PostInstall.pkg L450-Uninstall.pkg`.

### 1. OCLP root patches (needed after **every** macOS update)
OCLP only offers the **Modern Wireless** patch set when the Wi-Fi card looks like a Broadcom BCM4360,
so the card is spoofed only while patching (the spoof must be **off** for normal use – with it on,
AirportItlwm does not load):
```
bash PostInstall/wifi-spoof.sh on      # enables the BCM4360 DeviceProperties spoof in config.plist
# reboot
sudo "/Library/Application Support/Dortania/OpenCore-Patcher.app/Contents/MacOS/OpenCore-Patcher" --patch_sys_vol
bash PostInstall/wifi-spoof.sh off     # disables the spoof again
# reboot
```
A macOS update removes the patches, so the next boot has no graphics acceleration. With an animated
user picture (Memoji) this can show as a lock-screen loop (screen blanking every few seconds,
password field not usable); a static picture may avoid the loop, but the system stays slow until you
re-patch. Recovery: plug in Ethernet, SSH in, run the OCLP command above, reboot. (`wifi-spoof.sh` is for the Intel card only; a real Broadcom card needs no spoof.)

### 2. Post-install package (`PostInstall/L450-PostInstall.pkg`)
Installs into `/Library/Application Support/L450` plus one LaunchAgent / two LaunchDaemons; the EFI is
not touched and nothing needs a restart. Components that are already installed are pre-selected so
they are updated; unchecking one does not remove it (use `L450-Uninstall.pkg`). Older hand-installed
versions from earlier releases of this package (per-user `l450-muteled`, the `l450-codec` audio daemon,
now replaced by `ALC292ComboJack.kext`) are removed and moved to the Trash.

**l450-agent** (recommended): background agent for every user. F1 mute LED (`L450MuteLED.kext`,
already in the EFI), headphone anti-pop (an inaudible stream keeps the codec awake while headphones
are the output), the default input follows the headset jack (state from `ALC292ComboJack.kext`), and
the Bluetooth audio guard (Intel Bluetooth only, see below). Allow it in System Settings › General ›
Login Items & Extensions if macOS asks. Log: `/tmp/l450-agent.log`.

**Intel Bluetooth watchdog** (recommended with the Intel card; only offered when the Intel Bluetooth
driver is loaded): see "Bluetooth after sleep" below. Log: `/var/log/l450-btwatch.log`.

**OCLP guard** (optional, not selected on a first install; only offered when OCLP is installed):
automatic re-patching after macOS updates. OCLP itself offers to root patch after a macOS update, but without the spoof it does not see a Broadcom card, so it skips **Modern Wireless** and Wi-Fi
stays dead. `oclp-guard` is a LaunchDaemon that does the whole spoof routine at boot, without a
login or a click:
- checks OCLP's patch record for the current macOS build, including *Modern Wireless* and
  *Intel Broadwell* (not just "some patch ran");
- if they are missing: turns the spoof on, reboots, runs the root patch, turns the spoof off and
  reboots again;
- if the Mac was left booted with the spoof on: turns it off and reboots.

Each step is shown in a window ("Step 1 of 3" … "Step 3 of 3", and a final one with the patch sets
OCLP applied). Every restart asks **Restart Now** / **Remind Me in 30 Min** / **I'll Restart Later**
(no more prompts; the routine continues at your next restart). If nobody answers, the Mac restarts
automatically after 2 minutes (the window says so); at the login window it restarts right away.
If OCLP's own window opens after the update, close it (Cancel): the guard waits for it to be closed
and then patches by itself, using OCLP's command-line mode (same patches, plus Modern Wireless).

Max 3 attempts per macOS build (then it turns the spoof off and stops); disable with
`sudo touch /var/db/l450-oclp-guard.disable`; log in `/Library/Logs/L450-oclp-guard.log`. It mounts
the EFI partition only when it has to change the config, and unmounts it again afterwards.
**Keep Ethernet plugged in during macOS updates.** OCLP downloads the KDK ahead of an update, but
that download can fail; the root patch then has to download it at patch time, and Wi-Fi is off
while the card is spoofed.

**Uninstall:** open `L450-Uninstall.pkg`, or run
`sudo bash "/Library/Application Support/L450/uninstall.sh"`. Everything (files, logs, state) is moved
to a folder `L450-uninstalled-<date>` in the Trash; the EFI is not changed.

### 3. Fn keys: ThinkPad Assistant
The keyboard SSDT sends ThinkPad Assistant key codes (F4 mic mute, F7 display, F8 wireless,
F9 settings, F12 launcher).
- **Sequoia and older:** use ThinkPad Assistant 1.9.2.1 from GitHub (MSzturc/ThinkpadAssistant) as is.
- **Tahoe:** F12 does nothing in 1.9.2.1 because Launchpad was replaced by Apps.app.
  `Patches/ThinkpadAssistant-tahoe-F12.patch` (on tag `v1.9.2.1`) opens Launchpad where it exists
  and Apps.app otherwise; it also fixes the build on current Xcode. Build:
  `xcodebuild -project ThinkpadAssistant.xcodeproj -scheme ThinkpadAssistant -configuration Release ARCHS=x86_64 MACOSX_DEPLOYMENT_TARGET=11.0 CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build`
  (the upstream repository has no license file, so only the patch is shared here).

Karabiner-Elements is not needed.

## Audio (ALC292, layout 45)
`AppleALC.kext` in this EFI is AppleALC 1.9.8 with one added layout, **45** ("ALC292 for Lenovo
ThinkPad L450"; `Patches/AppleALC-ALC292-layout45.patch`). It is layout 28 plus:
- the **internal microphone** (digital mic next to the camera, pin 0x12) as its own input
  ("Internal Microphone"), separate from the headset mic of the combo jack (pin 0x1a, "Line In");
- no presence detection on the headset-mic pin: its sense line always reports "plugged in" on the L450.

Layout 28 is left unchanged. The dock connector pins (0x16/0x19) are not included.

**`ALC292ComboJack.kext`** (a Lilu plugin, already in the EFI; source and build script in
`Sources/ALC292ComboJack`) handles what AppleHDA does not do for this combo jack. It talks to the
codec from the kernel, so nothing has to be installed in macOS and `alc-verbs` is not needed:
- **Headset detection** (CTIA, e.g. Apple EarPods, or OMTP) on every plug-in, using the same codec
  coefficients as Linux `patch_realtek.c`. Without it, a headset sounds distant and hisses.
- **Headphones powered up at every insertion and after sleep.** With nothing plugged in, the jack
  is left in the BIOS state; otherwise the codec sometimes kept the headphone amp off.
- **Mic bias for the headset mic** while something is plugged in (AppleHDA only sets it while
  "Line In" is the selected input, which otherwise gives a continuous hiss).
- **No crackle at restart / shut down:** the outputs are muted and switched off before the power goes,
  and a plugged-in headset's jack is put back into the BIOS state (otherwise the speakers crackled
  when the BIOS initialised the codec again). Within ~30 s after playback AppleHDA still powers the
  codec down (D3) in its own shut down handler, after that quiet; the kext hooks
  `AppleHDADriver::systemWillShutdown` (Lilu) and quiets the codec again right after it, while the
  HDA controller is still up.
- **Sleep and wake:** the headphones are muted while the codec powers down for sleep, and the
  headset mode is restored as soon as the codec is back after wake (no re-detection, no hiss).
  A headset swapped while the laptop sleeps keeps the previous mode until it is plugged in again.
- With l450-agent: the **default input switches** to the headset mic when a headset with a mic is
  plugged in, and back to the internal mic when it is removed (headphones without a mic keep the
  internal mic).

Detection takes about 1 s for a headset with a mic, 1.5–2 s for headphones without one. A small pop
can be heard about 1 s after insertion (the jack mode switch); the sound itself is clean.

State and the last events are in the IORegistry (`ioreg -rc ALC292ComboJackCodec -d1`): `HeadsetState`
(`mic` / `nomic` / `none`), `Headset` (detection detail), `Events` (newest first, UTC). The kext only
matches the ALC292 (`IOHDACodecVendorID` 0x10EC0292); boot-arg `-alc292combooff` disables it.

## Fixes in this EFI
ACPI (sources in `ACPI-sources/`):
- **EC dead after sleep (lid + Fn keys stopped working after the first wake):** under macOS the BIOS
  leaves the EC in SMI mode after S3, so no SCI events (lid, Fn keys) reach the OS until reboot.
  `SSDT-PTSWAKTTS` sends ACPI_ENABLE (`0xF2` to SMI_CMD `0xB2`, values from the FADT) in `_WAK`.
  Needs the `_PTS→ZPTS` / `_WAK→ZWAK` renames.
- **Laptop waking every 5 minutes in sleep:** on AC with a full battery the EC reports "discharging",
  so macOS never sees the battery as fully charged and re-runs its battery gauging every 299 s,
  waking the machine each time. `SSDT-BATX` + the `BAT0._BST to XBST` patch report "not charging"
  in that case (wakes drop to about once per hour).
- **Pointer frozen ~0.5 s after Cmd+C / any key:** VoodooPS2 `QuietTimeAfterTyping` set to 0 in
  `SSDT-L450-KBRD` (raise it, e.g. 150000000 ns, if you want palm rejection while typing).
- **Lid events:** `SSDT-LID` notifies the LID device from `_Q2A/_Q2B`.

Kexts built with patches (sources in `Patches/`, base commits in the `*-base.txt` files):
- **VoodooRMI 1.4.3** (touchpad over SMBus):
  - `VoodooRMI-multifinger-stabiliser.patch`: three-finger drag and gestures no longer break when
    the sensor (18x10 electrodes) merges, drops or swaps fingers. Two merged fingers are recognised
    by their width and get a virtual third finger; vanished fingers are held; once three fingers are
    down they move together with the hand (motion from all contacts, merge jumps left out), so the
    dragged window follows the hand without jumps or sideways wobble; a one-frame dropout of all
    contacts no longer ends the drag (a real lift is detected within 60 ms). Two-finger scroll and
    the pointer are not changed. Raw sensor log in ioreg (F11 "L450 RawLog"), decoder `Patches/VoodooRMI-rawlog.py`.
  - `VoodooRMI-smbus-wake-retry.patch`: the touchpad and TrackPoint sometimes stayed dead after
    sleep (a single init at wake failed); the init is now retried, and checked again ~3 s after wake.
- **AirportItlwm** (itlwm master 53c51c2, Ventura target):
  - `AirportItlwm-self-heal.patch`: after some wakes Wi-Fi stayed "on" but never connected (every
    scan failed until Wi-Fi was switched off and on); it now does that off/on by itself.
  - `AirportItlwm-keep-aspm-l1.patch`: the driver turned off PCIe ASPM L1 on the Wi-Fi card, which
    kept the CPU package at PC3 when idle; it now only turns off L0s, and the package reaches PC6.
- **IntelBluetoothFirmware 2.5.3** + `IntelBluetoothFirmware-sync-abort.patch` (GPL-3.0): fixes a
  random boot kernel panic (backtrace "invalid frame pointer 0xe00002eb"): async USB aborts on
  timeout let a late completion write into a dead stack frame; the aborts are now synchronous.

Kexts written for this laptop (sources in `Sources/`):
- **ALC292ComboJack** (Lilu plugin): combo jack headset detection and codec handling, see "Audio".
- **L450MuteLED**: drives the F1 mute LED for l450-agent.

## Intel Wi-Fi / Bluetooth: limitations (things a Broadcom card would do)
The Intel 7265 works well for Wi-Fi and Bluetooth, but macOS is built for Broadcom/Apple cards:
- **No AWDL:** AirDrop, Apple Watch unlock, Sidecar, Universal Control and other Continuity
  features that need peer-to-peer Wi-Fi do not work.
- **Bluetooth audio dropouts.** Every Bluetooth LE connection attempt makes the Intel controller drop
  A2DP packets (a short gap in the sound). Most of them come from `rapportd`, on behalf of
  `knowledge-agent`. While Bluetooth audio plays, **l450-agent pauses both** (Intel Bluetooth only),
  and starts them again 60 s after playback stops. Opt out:
  `touch ~/Library/Application\ Support/L450/no-btguard`. A few dropouts a day can remain, mostly
  from macOS talking to your other Apple devices nearby.
  This shows up mainly with **Apple headphones (AirPods)**, which keep their own Bluetooth LE
  traffic going next to the audio (ear detection, battery, automatic switching). With other
  headphones (tested: Sony) dropouts were much rarer, so if they bother you, non-Apple Bluetooth
  headphones are a simple workaround.
- **Use 5 GHz Wi-Fi with Bluetooth audio.** On 2.4 GHz, Wi-Fi and Bluetooth share the band and the
  sound has frequent small drops.
- **AirPods auto-switching:** set "Connect to This Mac" to *When Last Connected to This Mac* (in the
  AirPods settings, on this Mac), and *Forget* the AirPods on old iPhones you no longer use;
  otherwise they may try to switch away mid-playback.
- **Bluetooth after sleep (btwatch):** after some wakes bluetoothd keeps its old session; every HCI
  command fails, devices look "connected" but are dead, and nothing connects until Bluetooth is
  switched off and on. The Intel Bluetooth watchdog (`L450-PostInstall.pkg`) detects this and restarts bluetoothd within about a
  second. After other wakes bluetoothd restarts by itself, or the Bluetooth LE side stays busy
  for about 30 s before macOS restarts it; in both cases headphones connect without any action.
- **Headphones that switch themselves off** while the laptop is awake may still show as
  "connected": the Intel controller does not always report the lost link. Disconnect them from the
  Bluetooth menu. If System Settings still shows a device wrongly after a bluetoothd restart, quit
  and reopen System Settings.
- **Broadcom option:** a supported Broadcom card (e.g. BCM94360NG / BCM94352Z) would fix all of the
  above. Caution: the L450 BIOS has a Wi-Fi card whitelist; check that your card is accepted before
  buying (or use a BIOS with the whitelist removed). With a Broadcom card, remove AirportItlwm,
  IntelBluetoothFirmware/IntelBTPatcher and the spoof entry; `wifi-spoof.sh` and the spoof part of
  oclp-guard are not needed. The agent's Bluetooth guard and btwatch switch themselves off.

## Apple Account: "This action could not be completed" / "An unknown error occurred"
Since about **18 November 2026** Apple checks the machine provisioning (anisette) data sent at sign-in
more strictly. A Mac that was provisioned before that may fail to sign in, or keep asking to "Update
Apple Account Settings", with **-22410** in the `akd` log, even with the right password and a valid
SMBIOS. Resetting the provisioning data fixes it (macOS creates new data at the next sign-in):
```
bash PostInstall/reset-adi.sh reset     # moves /var/db/fpsd to a backup; "restore" puts it back
```
Then sign in again in System Settings. Music/TV purchases may ask you to authorise the computer again.

## Known issues
- A small pop about 1 s after plugging in headphones (see "Audio").
- With headphones plugged in, a few small pops **in the headphones only** (never in the speakers)
  while the codec powers up or down: 4–5 right after wake and about 3 during boot (AppleHDA powering
  the codec up, before any other driver can act; Linux has the same clicks on this ThinkPad family),
  2 at restart / shut down (the headset mic bias switching off), and one after login. That last one
  is l450-agent's "anti-pop" stream waking the codec once, which saves a pop at the start of every
  later sound.
- **Booting with headphones plugged in leaves the speakers silent** after you unplug them, until
  the next boot without headphones. When macOS starts on the headphones, AppleHDA does not start the
  codec's internal speaker amplifier; plugging and unplugging later does not help. All codec widgets
  and coefficients that can be read look the same as after a speaker boot. It happens with
  ALC292ComboJack disabled too, and with another ALC292 layout (32), so it is caused by neither. Workaround: unplug the headphones before a
  restart or power-on (once booted on the speakers, plugging and unplugging works any number of times).
- Hibernation is not set up (`hibernatemode 0`, plain S3 sleep). It is not really needed: over
  about 3.5 hours of sleep on battery the charge did not drop by a single percent (so less than
  ~7% a day), and a full battery lasts well over a week asleep.
- Intel Wi-Fi/Bluetooth limitations: see above.

## Credits and licences
OpenCore, Lilu, AppleALC, VirtualSMC, WhateverGreen, RestrictEvents, CpuTscSync, FeatureUnlock,
ECEnabler and the other kexts belong to their authors (Acidanthera, Dortania, OpenIntelWireless,
VoodooSMBus, 0xFireWolf, ...) and keep their licences. The patches in `Patches/` follow the licence
of the project they apply to.
