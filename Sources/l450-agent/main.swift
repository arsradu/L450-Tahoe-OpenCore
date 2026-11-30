// l450-agent (formerly l450-muteled), user agent for the ThinkPad L450:
//  - F1 mute LED follows the output mute (sets "MuteLED" on the L450MuteLED kext service, which calls
//    HKEY.SSMS); listens to CoreAudio (mute, default device changes) and system wake;
//  - headphone anti-pop: an inaudible stream keeps the codec awake while headphones are the output;
//  - default input follows the headset jack (state from ALC292ComboJack.kext);
//  - Bluetooth audio guard (Intel Bluetooth only): pauses rapportd / knowledge-agent while BT audio plays.
import Foundation
import CoreAudio
import IOKit
import IOKit.kext
import AppKit

var currentDevice = AudioObjectID(kAudioObjectUnknown)
var lastSent: Bool? = nil

func log(_ s: String) {
    FileHandle.standardError.write("\(Date()) l450-agent: \(s)\n".data(using: .utf8)!)
}

func defaultOutputDevice() -> AudioObjectID {
    var dev = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
    return dev
}

// Mute address: main element if the device has it, otherwise channel 1.
func muteAddress(_ dev: AudioObjectID) -> AudioObjectPropertyAddress? {
    for element in [kAudioObjectPropertyElementMain, 1] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                              mScope: kAudioDevicePropertyScopeOutput,
                                              mElement: element)
        if AudioObjectHasProperty(dev, &addr) { return addr }
    }
    return nil
}

func isMuted(_ dev: AudioObjectID) -> Bool {
    guard var addr = muteAddress(dev) else { return false }
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &value)
    return value != 0
}

func setLED(_ on: Bool, force: Bool = false) {
    if !force, lastSent == on { return }
    let service = IOServiceGetMatchingService(0, IOServiceMatching("L450MuteLED"))
    guard service != 0 else { log("L450MuteLED service not found"); return }
    defer { IOObjectRelease(service) }
    let r = IORegistryEntrySetCFProperty(service, "MuteLED" as CFString, (on ? kCFBooleanTrue : kCFBooleanFalse))
    if r == KERN_SUCCESS { lastSent = on } else { log("set MuteLED failed: 0x\(String(r, radix: 16))") }
}

func sync(force: Bool = false) { setLED(isMuted(currentDevice), force: force) }

// The BIOS may switch the LED itself shortly after the F1 key press (and override us), so the state
// is applied right away and again after 0.7 s and 2 s.
let muteListener: AudioObjectPropertyListenerBlock = { _, _ in
    DispatchQueue.main.async { sync(force: true) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { sync(force: true) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { sync(force: true) }
}

func attach(to dev: AudioObjectID) {
    if currentDevice != kAudioObjectUnknown, var old = muteAddress(currentDevice) {
        AudioObjectRemovePropertyListenerBlock(currentDevice, &old, DispatchQueue.main, muteListener)
    }
    currentDevice = dev
    if var addr = muteAddress(dev) {
        AudioObjectAddPropertyListenerBlock(dev, &addr, DispatchQueue.main, muteListener)
    }
    sync(force: true)
}

// ---- Headphone anti-pop ----
// When nothing plays, AppleHDA puts the ALC292 into D3; waking it to D0 at the start of the next
// sound gives a small pop in headphones (Linux disables this power saving on the L450/T440 family
// "to avoid click noises"). While the output source is Headphones, an inaudible output stream
// (zeros) keeps the codec awake. Speakers are left alone, so their power saving is unchanged.
import AudioToolbox

var silentUnit: AudioUnit? = nil
let kHeadphones: UInt32 = 0x6864706e   // 'hdpn' data source of the built-in output

func outputSource(_ dev: AudioObjectID) -> UInt32? {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                          mScope: kAudioDevicePropertyScopeOutput,
                                          mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectHasProperty(dev, &addr) else { return nil }
    var src: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &src) == noErr ? src : nil
}

func startSilence() {
    if silentUnit != nil { return }
    var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                         componentSubType: kAudioUnitSubType_DefaultOutput,
                                         componentManufacturer: kAudioUnitManufacturer_Apple,
                                         componentFlags: 0, componentFlagsMask: 0)
    guard let comp = AudioComponentFindNext(nil, &desc) else { log("anti-pop: no output unit"); return }
    var unit: AudioUnit?
    guard AudioComponentInstanceNew(comp, &unit) == noErr, let u = unit else { log("anti-pop: unit failed"); return }
    var cb = AURenderCallbackStruct(inputProc: { _, _, _, _, _, ioData in
        if let abl = UnsafeMutableAudioBufferListPointer(ioData) {
            for b in abl where b.mData != nil { memset(b.mData, 0, Int(b.mDataByteSize)) }
        }
        return noErr
    }, inputProcRefCon: nil)
    AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                         &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
    guard AudioUnitInitialize(u) == noErr, AudioOutputUnitStart(u) == noErr else {
        AudioComponentInstanceDispose(u); log("anti-pop: start failed"); return
    }
    silentUnit = u
    log("anti-pop on (headphones)")
}

func stopSilence() {
    guard let u = silentUnit else { return }
    AudioOutputUnitStop(u); AudioUnitUninitialize(u); AudioComponentInstanceDispose(u)
    silentUnit = nil
    log("anti-pop off")
}

// An open output stream makes coreaudiod hold PreventUserIdleSystemSleep. macOS only idle-sleeps
// after the display has slept, so the silent stream runs only while the display is awake: it is
// stopped when the display sleeps (and before system sleep) and started again when it wakes.
// (A 3-minute idle rule caused a pop on the first sound after a short pause; removed.)
// NSWorkspace screen notifications do not reach this background agent, so the display state is
// read directly (CGDisplayIsAsleep) on every check; the notifications stay as a fast path.
import CoreGraphics
var displayAsleep = false
func updateAntiPop() {
    if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { displayAsleep = true }
    else if displayAsleep { displayAsleep = false }
    if outputSource(defaultOutputDevice()) == kHeadphones && !displayAsleep {
        startSilence()
    } else {
        stopSilence()
    }
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in
    displayAsleep = true; updateAntiPop()
}
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
    displayAsleep = false; updateAntiPop()
}

var srcAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                         mScope: kAudioDevicePropertyScopeOutput,
                                         mElement: kAudioObjectPropertyElementMain)
var srcDevice = AudioObjectID(kAudioObjectUnknown)
let srcListener: AudioObjectPropertyListenerBlock = { _, _ in DispatchQueue.main.async { updateAntiPop() } }
func watchSource(_ dev: AudioObjectID) {
    if srcDevice == dev { return }
    if srcDevice != kAudioObjectUnknown {
        AudioObjectRemovePropertyListenerBlock(srcDevice, &srcAddr, DispatchQueue.main, srcListener)
    }
    srcDevice = dev
    if AudioObjectHasProperty(dev, &srcAddr) {
        AudioObjectAddPropertyListenerBlock(dev, &srcAddr, DispatchQueue.main, srcListener)
    }
}

var defAddr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                         mScope: kAudioObjectPropertyScopeGlobal,
                                         mElement: kAudioObjectPropertyElementMain)
AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defAddr, DispatchQueue.main) { _, _ in
    attach(to: defaultOutputDevice())
    // the default output unit follows the new device; restart it there (or stop it)
    stopSilence(); watchSource(defaultOutputDevice()); updateAntiPop()
}
// Sleep stops the stream with the hardware; start it again after wake (and stop it before sleep,
// so the silent stream never keeps the machine awake)
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
    stopSilence()
}
// Started again as soon as possible after wake: AppleHDA powers the codec up at wake and, with no
// stream, puts it back into D3 within a few seconds; a stream started after that woke it again with
// a pop (was 3 s). Tried at 0.3 s, again at 1 s and 3 s in case CoreAudio was not ready yet.
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
    displayAsleep = false
    for t in [0.3, 1.0, 3.0] {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { watchSource(defaultOutputDevice()); updateAntiPop() }
    }
}

NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { recheck() }
}

// Safety net: once a minute (and every 2 s for the first minute, while CoreAudio may still be
// starting at login) re-check the default device and re-apply the LED state.
func recheck() {
    let dev = defaultOutputDevice()
    if dev != currentDevice || muteAddress(currentDevice) == nil { attach(to: dev) } else { sync(force: true) }
}
var startupChecks = 0
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { t in
    recheck(); startupChecks += 1
    if startupChecks >= 30 { t.invalidate() }
}
Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in recheck() }

// --- Bluetooth audio guard -----------------------------------------------------------------------
// On the Intel Wi-Fi/BT card, knowledge-agent (Siri/Spotlight suggestions, Screen Time "DuetSync")
// asks rapportd every few minutes for an on-demand Bluetooth LE link to another of the user's Apple
// devices. On this controller that LE connect never completes (~10 s timeout) and starves A2DP:
// Bluetooth headphones drop out for a few seconds. While audio plays on a Bluetooth output,
// knowledge-agent is unloaded (sync is only postponed); 60 s after Bluetooth playback stops it is
// loaded again. Opt out: create ~/Library/Application Support/L450/no-btguard
// knowledge-agent asked most often, but WiFiAgent, biomesyncd, assistantd, sharingd, ... all ask
// rapportd for the same on-demand links, so rapportd itself (user agent) is held as well.
let heldAgents: [(label: String, plist: String)] = [
    ("com.apple.knowledge-agent", "/System/Library/LaunchAgents/com.apple.knowledge-agent.plist"),
    ("com.apple.rapportd", "/System/Library/LaunchAgents/com.apple.rapportd-user.plist"),
]
let guardOptOut = NSHomeDirectory() + "/Library/Application Support/L450/no-btguard"
var kaHeld = false
var btIdleSince: Date? = nil
func launchctl(_ args: [String]) -> Int32 {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = args
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
}
func u32(_ dev: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32? {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = 0; var sz = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &v) == noErr ? v : nil
}
func btAudioPlaying() -> Bool {
    let dev = defaultOutputDevice()
    guard let t = u32(dev, kAudioDevicePropertyTransportType),
          t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE else { return false }
    return u32(dev, kAudioDevicePropertyDeviceIsRunningSomewhere) == 1
}
// Only on the Intel Bluetooth controller (IntelBluetoothFirmware); a Broadcom/Apple card does not
// need it, so the guard stays inactive there.
// (the IntelBluetoothFirmware service is not registered, so IOServiceMatching cannot find it;
// look for the loaded kext instead)
let intelBT: Bool = {
    let ids = ["com.zxystd.IntelBluetoothFirmware"] as CFArray
    guard let info = KextManagerCopyLoadedKextInfo(ids, nil)?.takeRetainedValue() as? [String: Any] else { return false }
    return !info.isEmpty
}()
func updateBTGuard() {
    if !intelBT { return }
    if FileManager.default.fileExists(atPath: guardOptOut) { releaseKA("opt-out"); return }
    if btAudioPlaying() {
        btIdleSince = nil
        if !kaHeld {
            let r = heldAgents.map { launchctl(["bootout", "gui/\(getuid())/\($0.label)"]) }
            kaHeld = true; log("BT audio playing: knowledge-agent + rapportd unloaded (\(r))")
        }
    } else if kaHeld {
        if btIdleSince == nil { btIdleSince = Date() }
        if Date().timeIntervalSince(btIdleSince!) >= 60 { releaseKA("BT audio stopped") }
    }
}
func releaseKA(_ why: String) {
    guard kaHeld else { return }
    let r = heldAgents.map { launchctl(["bootstrap", "gui/\(getuid())", $0.plist]) }
    kaHeld = false; btIdleSince = nil; log("\(why): knowledge-agent + rapportd loaded again (\(r))")
}
// never leave it unloaded: put it back on quit/logout
signal(SIGTERM, SIG_IGN)
let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSrc.setEventHandler { releaseKA("agent exiting"); exit(0) }
termSrc.resume()
log("BT guard: Intel Bluetooth \(intelBT ? "found - active" : "not found - inactive")")

attach(to: defaultOutputDevice())
watchSource(defaultOutputDevice())
updateAntiPop()
Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in watchSource(defaultOutputDevice()); updateAntiPop(); updateBTGuard() }
// --- Default input follows the headset -----------------------------------------------------------
// The ALC292ComboJack kext publishes "HeadsetState" on its ALC292ComboJackCodec service: "mic"
// (headset with a microphone), "nomic" (headphones without one) or "none". Without the kext (or
// while it is in standby) the older l450-codec root daemon writes the same to /var/run/l450-headset. On a change the default input becomes
// the combo-jack mic ("Line In", data source 'line') for "mic", else the internal mic (data source
// 'imic'). Only on changes, so a manual choice stays until the next plug event.
let headsetFile = "/var/run/l450-headset"
var lastHeadsetState = ""
func inputDevice(withSource want: UInt32) -> AudioObjectID? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var sz: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz) == noErr else { return nil }
    var ids = [AudioObjectID](repeating: 0, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &sz, &ids) == noErr else { return nil }
    for d in ids {
        var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(d, &sa) else { continue }
        var v: UInt32 = 0; var vs = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(d, &sa, 0, nil, &vs, &v) == noErr && v == want { return d }
    }
    return nil
}
func kextHeadsetState() -> String? {
    let svc = IOServiceGetMatchingService(0, IOServiceMatching("ALC292ComboJackCodec"))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    func prop(_ k: String) -> String? {
        IORegistryEntryCreateCFProperty(svc, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
    }
    guard prop("Mode") == "active" else { return nil }
    return prop("HeadsetState")
}
func headsetState() -> String? {
    if let st = kextHeadsetState() { return st }
    return (try? String(contentsOfFile: headsetFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
}
func updateDefaultInput() {
    guard let st = headsetState(), !st.isEmpty, st != lastHeadsetState else { return }
    let first = lastHeadsetState.isEmpty
    lastHeadsetState = st
    if first { return }   // agent (re)start: keep whatever is selected now
    let want: UInt32 = st == "mic" ? 0x6c696e65 /* 'line' */ : 0x696d6963 /* 'imic' */
    guard var dev = inputDevice(withSource: want) else { log("default input: no device with source \(want)"); return }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let r = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &dev)
    log("headset \(st): default input -> \(st == "mic" ? "Line In" : "Internal Microphone") (\(r))")
}
updateDefaultInput()
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in updateDefaultInput() }
log("running")
RunLoop.main.run()
