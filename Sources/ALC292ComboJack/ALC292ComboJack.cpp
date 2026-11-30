//
//  ALC292ComboJack - combo jack handling for Realtek ALC292 (ThinkPad L450 and similar), Lilu plugin.
//
//  Talks to the codec in the kernel through IOHDACodecDevice::executeVerb (IOHDAFamily), the same
//  function AppleALC hooks and its alc-verb user client uses. The symbol is resolved through Lilu
//  when IOHDAFamily loads (it lives in the OCLP-restored AppleHDA, not in the boot kernel collection,
//  so the kext cannot link against it directly).
//
//  What it does (the logic of the former l450-codec user-space daemon):
//    - headphone pin sense polled every 50 ms;
//    - on insertion: waits 0.5 s for the codec's own headphone power-up, then CTIA/OMTP detection
//      (headphone output muted meanwhile) and the matching headset mode (vendor coefficients on
//      NID 0x20, as Linux patch_realtek.c does for 0x10ec0292); mic bias of the combo-jack mic pin
//      kept on while plugged in;
//    - unplugged: jack left in the BIOS default state;
//    - after wake: EAPD on the output pins + jack state applied again (AppleHDA re-initialises the
//      codec right after wake, so up to 3 attempts);
//    - before restart / shut down: codec quieted (pins off, EAPD off), which stops the pops;
//    - state published in the IORegistry (ALC292ComboJackCodec): HeadsetState = mic / nomic / none,
//      Headset (detection detail), Events (last changes, UTC time).
//  Standby: while a user client of AppleALC's ALCUserClientProvider is open (the old l450-codec
//  daemon, or alc-verb) the kext only reads, so the two never fight over the codec.
//
//  Disable: boot-arg -alc292combooff
//
//  Licence: GPL-2.0 (headset mode sequences follow Linux sound/pci/hda/patch_realtek.c).
//

#include <Headers/plugin_start.hpp>
#include <Headers/kern_api.hpp>
#include <Headers/kern_util.hpp>
#include <IOKit/IOService.h>
#include <IOKit/IOUserClient.h>
#include <IOKit/IOWorkLoop.h>
#include <IOKit/IOTimerEventSource.h>
#include <IOKit/IOLib.h>
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/RootDomain.h>
#include <kern/clock.h>

// ---------------------------------------------------------------- Lilu part: find executeVerb

static const char *kextPathHDAFamily[] {
	"/System/Library/Extensions/AppleHDA.kext/Contents/PlugIns/IOHDAFamily.kext/Contents/MacOS/IOHDAFamily",
};
static const char *kextPathAppleHDA[] {
	"/System/Library/Extensions/AppleHDA.kext/Contents/MacOS/AppleHDA",
};
static KernelPatcher::KextInfo kextList[] {
	{ "com.apple.iokit.IOHDAFamily", kextPathHDAFamily, arrsize(kextPathHDAFamily), {true}, {}, KernelPatcher::KextInfo::Unloaded },
	{ "com.apple.driver.AppleHDA", kextPathAppleHDA, arrsize(kextPathAppleHDA), {true}, {}, KernelPatcher::KextInfo::Unloaded },
};

// IOReturn IOHDACodecDevice::executeVerb(uint16_t nid, uint16_t verb, uint16_t param, unsigned int *out, bool wait)
using t_executeVerb = IOReturn (*)(void *codec, uint16_t nid, uint16_t verb, uint16_t param, unsigned int *out, bool wait);
static constexpr const char *symExecuteVerb = "__ZN16IOHDACodecDevice11executeVerbEtttPjb";
static volatile mach_vm_address_t gExecuteVerb = 0;

// AppleHDADriver::systemWillShutdown(unsigned int): AppleHDA powers the codec down there, late in a
// restart, after our quiet at kIOMessageSystemWillRestart (see afterAppleHDAShutdown)
static constexpr const char *symHDAShutdown = "__ZN14AppleHDADriver18systemWillShutdownEj";
using t_hdaShutdown = void (*)(void *that, unsigned int specifier);
static mach_vm_address_t gOrgHDAShutdown = 0;
static int gHDAShutdownHook = 0;          // 0 not tried, 1 routed, -1 failed
static void hdaShutdownWrapper(void *that, unsigned int specifier);

static void onKextLoad(void *, KernelPatcher &patcher, size_t index, mach_vm_address_t address, size_t size) {
	if (index == kextList[1].loadIndex) {
		KernelPatcher::RouteRequest req(symHDAShutdown, hdaShutdownWrapper, gOrgHDAShutdown);
		if (patcher.routeMultiple(index, &req, 1, address, size)) {
			gHDAShutdownHook = 1;
			SYSLOG("cj", "AppleHDADriver::systemWillShutdown routed");
		} else {
			gHDAShutdownHook = -1;
			SYSLOG("cj", "AppleHDADriver::systemWillShutdown NOT routed (error %d)", patcher.getError());
			patcher.clearError();
		}
		return;
	}
	if (index != kextList[0].loadIndex)
		return;
	auto a = patcher.solveSymbol(index, symExecuteVerb, address, size);
	if (a) {
		gExecuteVerb = a;
		SYSLOG("cj", "IOHDACodecDevice::executeVerb found");
	} else {
		SYSLOG("cj", "IOHDACodecDevice::executeVerb NOT found (error %d)", patcher.getError());
		patcher.clearError();
	}
}

static void pluginStart() {
	SYSLOG("cj", "ALC292ComboJack plugin start");
	lilu.onKextLoadForce(kextList, arrsize(kextList), onKextLoad);
}

static const char *bootargOff[]   { "-alc292combooff" };
static const char *bootargDebug[] { "-alc292combodbg" };
static const char *bootargBeta[]  { "-alc292combobeta" };

PluginConfiguration ADDPR(config) {
	xStringify(PRODUCT_NAME),
	parseModuleVersion(xStringify(MODULE_VERSION)),
	LiluAPI::AllowNormal,
	bootargOff, arrsize(bootargOff),
	bootargDebug, arrsize(bootargDebug),
	bootargBeta, arrsize(bootargBeta),
	KernelVersion::BigSur,
	KernelVersion::Tahoe,
	pluginStart
};

// ---------------------------------------------------------------- codec driver (one per ALC292)

#define SET_POWER_STATE        0x705
#define SET_PIN_WIDGET_CONTROL 0x707
#define SET_EAPD_BTLENABLE     0x70c
#define GET_PARAMETER          0xf00
#define GET_POWER_STATE        0xf05
#define GET_CHANNEL_STREAMID   0xf06
#define GET_PIN_WIDGET_CONTROL 0xf07
#define GET_PIN_SENSE          0xf09
#define GET_EAPD_BTLENABLE     0xf0c
#define SET_COEF_INDEX         0x5      // 4-bit verbs, 16-bit payload
#define SET_PROC_COEF          0x4
#define GET_PROC_COEF          0xc
#define SET_AMP_GAIN_MUTE      0x3
#define GET_AMP_GAIN_MUTE      0xb      // 4-bit verb; param 0xa000 = output amp, left

// L450 pins (also the usual ALC292 ThinkPad layout)
static constexpr uint16_t pinSpeaker = 0x14, pinHeadphone = 0x15, pinDock = 0x16, pinJackMic = 0x1a, nidVendor = 0x20;
static constexpr uint16_t outPins[] { pinSpeaker, pinHeadphone, pinDock };

// Headset modes (coefficients on NID 0x20), Linux patch_realtek.c for 0x10ec0292
static constexpr uint16_t modeCTIA = 0xd429, modeOMTP = 0xe429;
#define PROBE_N     6    // samples of coef 0x6c per probe
#define PROBE_CLEAR 5    // hits out of PROBE_N that count as a clear result

#define POLL_MS      50
#define EVENTS_MAX   16

class ALC292ComboJackCodec : public IOService {
	OSDeclareDefaultStructors(ALC292ComboJackCodec)
public:
	bool start(IOService *provider) override;
	void stop(IOService *provider) override;
	void afterAppleHDAShutdown();            // called from the AppleHDADriver::systemWillShutdown hook
	static ALC292ComboJackCodec *instance;
private:
	IOService *codec {nullptr};
	IOService *alcProvider {nullptr};        // AppleALC's ALCUserClientProvider (alc-verbs), if any
	IOWorkLoop *workLoop {nullptr};
	IOTimerEventSource *timer {nullptr};
	IONotifier *pmNotifier {nullptr};

	bool ready {false};                      // executeVerb known, first state applied
	bool standby {false};                    // a user client of ALCUserClientProvider is open
	bool halted {false};                     // quieted for restart / shut down
	volatile bool asleep {false};            // between the system sleep and wake messages
	int outCount {0};                        // consecutive "jack out" readings
	bool sleepMuted {false};                 // headphone amp muted by us for sleep
	bool hpWasMuted {false};                 // ... and whether it was muted before
	int jackState {-1};                      // last seen headphone presence
	uint32_t ticks {0};
	uint16_t knownMode {0};                  // headset mode found by the last detection (0 = none)
	bool knownMic {false};
	int wakeStep {0};                        // > 0: wake re-apply pending (attempt number)
	uint64_t wakeAt {0};                     // uptime ms of the next wake attempt
	const char *state {"none"};
	char detail[96] {};
	char events[EVENTS_MAX][96] {};
	unsigned eventCount {0};
	int lastActivity {-1};                   // bit 0: speaker DAC on a stream, bit 1: AFG in D3

	bool verb(uint16_t nid, uint16_t v, uint16_t param, uint32_t *out = nullptr);
	uint32_t coefRead(uint16_t idx);
	bool coefWrite(uint16_t idx, uint16_t val);
	bool headphonesIn();
	int jackSense();
	void ensureBias();
	int probe(uint16_t mode);
	bool jackHeadset();
	bool jackIdle();
	bool headsetOk();
	bool doWake();
	bool restoreJack();
	bool hpMuted();
	void hpMute(bool m) { verb(pinHeadphone, SET_AMP_GAIN_MUTE, m ? 0xb080 : 0xb000); }
	void sleepUnmute();
	static IOReturn sleepAction(OSObject *owner, void *, void *, void *, void *);
	static IOReturn notSleepAction(OSObject *owner, void *, void *, void *, void *);
	bool doQuiet();
	static IOReturn hdaShutdownAction(OSObject *owner, void *, void *, void *, void *);
	int hookShown {-2};
	bool checkStandby();
	void poll();
	void event(const char *fmt, ...) __attribute__((format(printf, 2, 3)));
	void publishState();
	void publish(const char *key, uint64_t value) { setProperty(key, value, 64); }
	static uint64_t uptimeMs();
	static void timerFired(OSObject *owner, IOTimerEventSource *sender);
	static IOReturn powerHandler(void *target, void *ref, UInt32 type, IOService *provider, void *arg, vm_size_t size);
	static IOReturn quietAction(OSObject *owner, void *, void *, void *, void *);
};

OSDefineMetaClassAndStructors(ALC292ComboJackCodec, IOService)

ALC292ComboJackCodec *ALC292ComboJackCodec::instance = nullptr;

static void hdaShutdownWrapper(void *that, unsigned int specifier) {
	reinterpret_cast<t_hdaShutdown>(gOrgHDAShutdown)(that, specifier);
	if (ALC292ComboJackCodec::instance)
		ALC292ComboJackCodec::instance->afterAppleHDAShutdown();
}

uint64_t ALC292ComboJackCodec::uptimeMs() {
	uint64_t abs = 0, ns = 0;
	clock_get_uptime(&abs);
	absolutetime_to_nanoseconds(abs, &ns);
	return ns / 1000000;
}

bool ALC292ComboJackCodec::verb(uint16_t nid, uint16_t v, uint16_t param, uint32_t *out) {
	auto fn = reinterpret_cast<t_executeVerb>(gExecuteVerb);
	if (!fn || !codec)
		return false;
	unsigned int r = 0;
	IOReturn ret = fn(codec, nid, v, param, &r, true);
	if (out) *out = r;
	return ret == kIOReturnSuccess;
}

uint32_t ALC292ComboJackCodec::coefRead(uint16_t idx) {
	uint32_t v = 0;
	verb(nidVendor, SET_COEF_INDEX, idx);
	verb(nidVendor, GET_PROC_COEF, 0, &v);
	return v;
}

// AppleHDA uses the same coefficient index register now and then, so an index + value pair can
// race with it. Writes are read back and retried; 0x6c and 0x76 read back differently by design.
bool ALC292ComboJackCodec::coefWrite(uint16_t idx, uint16_t val) {
	for (int tries = 0; tries < 4; tries++) {
		if (!verb(nidVendor, SET_COEF_INDEX, idx) || !verb(nidVendor, SET_PROC_COEF, val))
			continue;
		if (idx == 0x6c || idx == 0x76)
			return true;
		if (coefRead(idx) == val)
			return true;
	}
	return false;
}

// 1 = in, 0 = out, -1 = no answer (codec not reachable, e.g. right after wake)
int ALC292ComboJackCodec::jackSense() {
	uint32_t v = 0;
	if (!verb(pinHeadphone, GET_PIN_SENSE, 0, &v))
		return -1;
	return (v & 0x80000000) != 0;
}

bool ALC292ComboJackCodec::headphonesIn() {
	return jackSense() == 1;
}

// Mic bias of the combo-jack mic pin (pin control 0x24 = input + VREF 80%). AppleHDA only sets it
// while "Line In" is the active input; without it a CTIA headset hisses and the probes see no mic.
void ALC292ComboJackCodec::ensureBias() {
	uint32_t v = 0;
	if (verb(pinJackMic, GET_PIN_WIDGET_CONTROL, 0, &v) && (v & 0x27) != 0x24)
		verb(pinJackMic, SET_PIN_WIDGET_CONTROL, 0x24);
}

// One probe: bias on, mode set, then count how many of PROBE_N samples of coef 0x6c carry the
// "matching headset" bits 0x1c (Linux: CTIA if (0x6c & 0x1c) == 0x1c with 0x6b = 0xd429).
int ALC292ComboJackCodec::probe(uint16_t mode) {
	ensureBias();
	coefWrite(0x76, 0x0008);
	coefWrite(0x18, 0x7388);
	coefWrite(0x6b, mode);
	IOSleep(150);
	int hits = 0;
	for (int k = 0; k < PROBE_N; k++) {
		IOSleep(50);
		if ((coefRead(0x6c) & 0x1c) == 0x1c)
			hits++;
	}
	return hits;
}

// Headset with a mic: CTIA if the CTIA probe is clear, else OMTP if the OMTP probe is clear, else
// (3-pole headphones give random, unclear results; either mode sounds right) CTIA, state "nomic".
// The headphone output is muted meanwhile (mode switches are audible) and unmuted afterwards.
bool ALC292ComboJackCodec::jackHeadset() {
	verb(pinHeadphone, SET_AMP_GAIN_MUTE, 0xb080);       // output, L+R, mute
	int ctiaHits = probe(modeCTIA), omtpHits = -1;
	bool ctia = true;
	if (ctiaHits < PROBE_CLEAR) {
		omtpHits = probe(modeOMTP);
		ctia = omtpHits < PROBE_CLEAR;
	}
	bool ok = coefWrite(0x6b, ctia ? modeCTIA : modeOMTP);
	ok &= coefWrite(0x76, 0x0008);
	ok &= coefWrite(0x18, 0x7388);
	IOSleep(50);
	if (headphonesIn())
		verb(pinHeadphone, SET_AMP_GAIN_MUTE, 0xb000);   // output, L+R, unmuted
	bool mic = omtpHits < 0 || !ctia;
	state = mic ? "mic" : "nomic";
	knownMode = ctia ? modeCTIA : modeOMTP;
	knownMic = mic;
	if (omtpHits < 0)
		snprintf(detail, sizeof(detail), "CTIA, CTIA probe %d/%d", ctiaHits, PROBE_N);
	else
		snprintf(detail, sizeof(detail), "%s, CTIA probe %d/%d, OMTP probe %d/%d%s", ctia ? "CTIA" : "OMTP",
		         ctiaHits, PROBE_N, omtpHits, PROBE_N, mic ? "" : " (headphones, no mic)");
	return ok;
}

// Unplugged: BIOS default state (0x6b=0x5029 0x76=0x0009 0x18=0x7208). Leaving the jack in CTIA mode
// kept the codec from powering up its headphone amp on the next insertion (no sound at all).
bool ALC292ComboJackCodec::jackIdle() {
	state = "none";
	knownMode = 0;
	snprintf(detail, sizeof(detail), "nothing plugged in");
	bool ok = coefWrite(0x6b, 0x5029);
	ok &= coefWrite(0x76, 0x0009);
	ok &= coefWrite(0x18, 0x7208);
	return ok;
}

bool ALC292ComboJackCodec::headsetOk() {
	uint32_t v = coefRead(0x6b);
	return v == modeCTIA || v == modeOMTP;
}

bool ALC292ComboJackCodec::doWake() {
	bool ok = true;
	for (auto p : outPins)
		ok &= verb(p, SET_EAPD_BTLENABLE, 2);
	jackState = headphonesIn();
	ok &= jackState ? jackHeadset() : jackIdle();
	return ok;
}

// After wake: no new detection (each probe switches the jack mode, which is audible, and AppleHDA
// may reset the codec more than once after wake). The headset found before sleep is restored, and
// only what was actually lost is written. Detection only if nothing was known yet.
bool ALC292ComboJackCodec::restoreJack() {
	bool ok = true;
	for (auto p : outPins) {
		uint32_t e = 0;
		if (!verb(p, GET_EAPD_BTLENABLE, 0, &e) || (e & 0x2) == 0)
			ok &= verb(p, SET_EAPD_BTLENABLE, 2);
	}
	bool in = headphonesIn();
	jackState = in;
	if (!in) {
		if (knownMode || coefRead(0x6b) != 0x5029)
			ok &= jackIdle();
		else
			snprintf(detail, sizeof(detail), "nothing plugged in");
		return ok;
	}
	if (!knownMode)
		return ok & jackHeadset();
	ensureBias();
	if (coefRead(0x6b) != knownMode) {
		bool wasMuted = hpMuted();
		if (!wasMuted) hpMute(true);          // the mode switch is audible
		ok &= coefWrite(0x76, 0x0008);
		ok &= coefWrite(0x18, 0x7388);
		ok &= coefWrite(0x6b, knownMode);
		if (!wasMuted) { IOSleep(30); hpMute(false); }
		snprintf(detail, sizeof(detail), "%s restored (%s)", knownMode == modeCTIA ? "CTIA" : "OMTP", knownMic ? "mic" : "no mic");
	} else {
		snprintf(detail, sizeof(detail), "%s kept (%s)", knownMode == modeCTIA ? "CTIA" : "OMTP", knownMic ? "mic" : "no mic");
	}
	state = knownMic ? "mic" : "nomic";
	return ok;
}

bool ALC292ComboJackCodec::hpMuted() {
	uint32_t v = 0;
	verb(pinHeadphone, GET_AMP_GAIN_MUTE, 0xa000, &v);
	return (v & 0x80) != 0;
}

// Undo the sleep mute (keeps a mute that was there before sleep)
void ALC292ComboJackCodec::sleepUnmute() {
	if (!sleepMuted)
		return;
	sleepMuted = false;
	if (!hpWasMuted && headphonesIn())
		hpMute(false);
}

// Before sleep: headphone amp muted, so the codec powering down is not heard (2 pops)
IOReturn ALC292ComboJackCodec::sleepAction(OSObject *owner, void *, void *, void *, void *) {
	auto self = OSDynamicCast(ALC292ComboJackCodec, owner);
	if (!self || self->halted)
		return kIOReturnSuccess;
	if (self->ready && !self->standby && gExecuteVerb && self->jackState == 1 && !self->sleepMuted) {
		self->hpWasMuted = self->hpMuted();
		if (!self->hpWasMuted)
			self->hpMute(true);
		self->sleepMuted = true;
		self->event("sleep: headphones muted%s", self->hpWasMuted ? " (were muted already)" : "");
	} else {
		self->event("sleep");
	}
	self->asleep = true;
	return kIOReturnSuccess;
}

IOReturn ALC292ComboJackCodec::notSleepAction(OSObject *owner, void *, void *, void *, void *) {
	auto self = OSDynamicCast(ALC292ComboJackCodec, owner);
	if (!self)
		return kIOReturnSuccess;
	self->asleep = false;
	self->sleepUnmute();
	self->event("sleep cancelled");
	return kIOReturnSuccess;
}

// Before restart / shut down: output amps muted first, then AFG D0, output pins off, EAPD off, jack
// in the BIOS state (stops the 2-3 pops of a restart; muting first so the rest is not heard either).
bool ALC292ComboJackCodec::doQuiet() {
	for (auto p : outPins)
		verb(p, SET_AMP_GAIN_MUTE, 0xb080);
	IOSleep(10);
	bool ok = verb(0x01, SET_POWER_STATE, 0);
	IOSleep(20);
	for (auto p : outPins) {
		ok &= verb(p, SET_PIN_WIDGET_CONTROL, 0);
		ok &= verb(p, SET_EAPD_BTLENABLE, 0);
	}
	// Headset plugged in: jack back to the BIOS state and mic bias off (outputs are already off, so
	// this is not heard). Restarting with the jack in CTIA mode gave a crackle in the speakers when
	// the BIOS initialised the codec again; with nothing plugged in the jack is already there.
	if (coefRead(0x6b) != 0x5029) {
		ok &= verb(pinJackMic, SET_PIN_WIDGET_CONTROL, 0);
		ok &= coefWrite(0x6b, 0x5029);
		ok &= coefWrite(0x76, 0x0009);
		ok &= coefWrite(0x18, 0x7208);
	}
	return ok;
}

// AppleHDA has just run its own shut down handling (it powers the codec down when the output
// stream was still running, i.e. within ~30 s after playback, which crackled at the next BIOS
// init); quiet the codec again while the HDA controller is still up (the controller shuts down
// after AppleHDA, as its parent in the power tree).
IOReturn ALC292ComboJackCodec::hdaShutdownAction(OSObject *owner, void *, void *, void *, void *) {
	auto self = OSDynamicCast(ALC292ComboJackCodec, owner);
	if (!self || !self->ready || self->standby || !gExecuteVerb)
		return kIOReturnSuccess;
	// (NVRAM restart trace 2026-11-29: right after playback the AFG was in D3 here; D3 at the reset
	// is what crackles in the speakers when the BIOS initialises the codec)
	// Only when AppleHDA changed something: after an idle restart it leaves the codec as our quiet
	// left it, and the quiet is then not sent a second time.
	self->halted = true;
	uint32_t a = 0, c = 0, e = 0;
	bool changed = (self->verb(0x01, GET_POWER_STATE, 0, &a) && (a & 0xf) != 0);
	for (auto p : outPins) {
		if (self->verb(p, GET_PIN_WIDGET_CONTROL, 0, &c) && (c & 0xc0) != 0)
			changed = true;
		if (self->verb(p, GET_EAPD_BTLENABLE, 0, &e) && (e & 0x2) != 0)
			changed = true;
	}
	if (!changed) {
		self->event("AppleHDA shut down: codec unchanged");
		return kIOReturnSuccess;
	}
	bool ok = self->doQuiet();
	self->event("quiet after AppleHDA shut down: %s", ok ? "ok" : "error");
	return kIOReturnSuccess;
}

void ALC292ComboJackCodec::afterAppleHDAShutdown() {
	if (workLoop)
		workLoop->runAction(hdaShutdownAction, this);
}

// True while someone else (the l450-codec daemon, alc-verb) has AppleALC's user client open.
bool ALC292ComboJackCodec::checkStandby() {
	if (!alcProvider) {
		auto match = IOService::serviceMatching("ALCUserClientProvider");
		if (match) {
			alcProvider = IOService::copyMatchingService(match);
			match->release();
		}
		if (!alcProvider)
			return false;
	}
	bool open = false;
	auto it = alcProvider->getChildIterator(gIOServicePlane);
	if (it) {
		while (auto o = it->getNextObject())
			if (OSDynamicCast(IOUserClient, o)) { open = true; break; }
		it->release();
	}
	return open;
}

void ALC292ComboJackCodec::event(const char *fmt, ...) {
	clock_sec_t s = 0; clock_usec_t us = 0;
	clock_get_calendar_microtime(&s, &us);
	unsigned d = (unsigned)(s % 86400);
	char msg[80];
	va_list va;
	va_start(va, fmt);
	vsnprintf(msg, sizeof(msg), fmt, va);
	va_end(va);
	char *slot = events[eventCount % EVENTS_MAX];
	snprintf(slot, sizeof(events[0]), "%02u:%02u:%02u UTC %s", d / 3600, d / 60 % 60, d % 60, msg);
	eventCount++;
	auto arr = OSArray::withCapacity(EVENTS_MAX);
	if (arr) {
		unsigned n = eventCount < EVENTS_MAX ? eventCount : EVENTS_MAX;
		for (unsigned i = 0; i < n; i++) {     // newest first
			auto str = OSString::withCString(events[(eventCount - 1 - i) % EVENTS_MAX]);
			if (str) { arr->setObject(str); str->release(); }
		}
		setProperty("Events", arr);
		arr->release();
	}
	IOLog("ALC292ComboJack: %s\n", msg);
}

void ALC292ComboJackCodec::publishState() {
	setProperty("HeadsetState", state);
	setProperty("Headset", detail);
	uint32_t m = coefRead(0x6b);
	publish("HeadsetModeCoef", m);
}

void ALC292ComboJackCodec::poll() {
	if (halted)
		return;
	if (asleep) {
		// between sleep and the wake message: no decisions about the jack, but as soon as the codec
		// answers again after wake and lost the headset mode (AppleHDA re-initialises it), the known
		// mode is put back at once (otherwise EarPods hiss until the wake message)
		if (ready && !standby && gExecuteVerb && knownMode && jackSense() == 1 && coefRead(0x6b) != knownMode) {
			bool ok = restoreJack();
			event("early wake restore: %s, %s", ok ? "ok" : "error", detail);
			publishState();
		}
		return;
	}
	if (!gExecuteVerb) {
		setProperty("Mode", "waiting for IOHDAFamily");
		return;
	}
	ticks++;
	if (ticks % 10 == 1 && hookShown != gHDAShutdownHook) {
		hookShown = gHDAShutdownHook;
		setProperty("AppleHDAShutdownHook", hookShown == 1 ? "routed" : hookShown < 0 ? "failed" : "AppleHDA not loaded yet");
	}
	if (ticks % 10 == 1) {                  // every 0.5 s
		bool sb = checkStandby();
		if (sb != standby || !ready) {
			standby = sb;
			setProperty("Mode", sb ? "standby (AppleALC user client open, l450-codec daemon?)" : "active");
			event(sb ? "standby: AppleALC user client open" : "active");
			if (!sb) {                          // (re)gained control: apply everything once
				bool ok = doWake();
				event("%s: %s, %s", ready ? "resumed" : "started", ok ? "ok" : "error", detail);
				publishState();
			}
			ready = true;
		}
		publish("Polls", ticks);
	}
	if (standby) {
		if (ticks % 10 == 1) setProperty("HeadphonesIn", headphonesIn() ? kOSBooleanTrue : kOSBooleanFalse);
		return;
	}

	// wake re-apply: AppleHDA re-initialises the codec right after wake; up to 3 attempts
	// wake: AppleHDA re-initialises the codec right after wake, maybe more than once; checked 3 times
	// (at once, 1.5 s, 3 s after the wake message), restoreJack() only writes what was lost
	if (wakeStep > 0 && uptimeMs() >= wakeAt) {
		bool ok = restoreJack();
		sleepUnmute();
		event("wake check %d: %s, %s", wakeStep, ok ? "ok" : "error", detail);
		publishState();
		if (wakeStep >= 3) {
			wakeStep = 0;
		} else {
			wakeStep++;
			wakeAt = uptimeMs() + 1500;
		}
		return;
	}

	// Audio activity in Events: a restart while the stream is still running after playback (macOS
	// stops it some time after the sound ends) gives one crackle in the speakers that the codec
	// cannot prevent; this shows how long that takes.
	{
		uint32_t a = 0, st = 0;
		if (verb(0x01, GET_POWER_STATE, 0, &a) && verb(0x02, GET_CHANNEL_STREAMID, 0, &st)) {
			int act = ((st & 0xf0) ? 1 : 0) | ((a & 0xf) == 3 ? 2 : 0);
			if (act != lastActivity) {
				if (lastActivity >= 0)
					event("audio: stream %s, codec %s", (act & 1) ? "on" : "off", (act & 2) ? "D3" : "D0");
				lastActivity = act;
			}
		}
	}

	int sense = jackSense();
	if (sense < 0)                           // no answer: decide nothing
		return;
	bool in = sense == 1;
	// pulled out only after two "out" readings in a row (a wrong reading cost a full re-detection)
	if (!in && jackState == 1 && ++outCount < 2)
		return;
	if (in || jackState != 1)
		outCount = 0;
	if (in && jackState == 1 && ticks % 10 == 0)
		ensureBias();
	if (in && jackState == 1 && ticks % 600 == 0 && !headsetOk()) {   // safety check every 30 s
		bool ok = restoreJack();
		event("check: headset mode lost: %s, %s", ok ? "ok" : "error", detail);
		publishState();
	}
	setProperty("HeadphonesIn", in ? kOSBooleanTrue : kOSBooleanFalse);
	if (in == (jackState == 1))
		return;
	if (in) {
		// let the codec finish its own headphone power-up first (probing at once left them silent)
		IOSleep(500);
		if (!headphonesIn())
			return;
		jackState = 1;
		bool ok = jackHeadset();
		event("plugged in: %s, %s", ok ? "ok" : "error", detail);
	} else {
		jackState = 0;
		bool ok = jackIdle();
		event("unplugged: %s", ok ? "ok" : "error");
	}
	publishState();
}

void ALC292ComboJackCodec::timerFired(OSObject *owner, IOTimerEventSource *sender) {
	auto self = OSDynamicCast(ALC292ComboJackCodec, owner);
	if (!self)
		return;
	self->poll();
	if (!self->halted)
		sender->setTimeoutMS(POLL_MS);
}

IOReturn ALC292ComboJackCodec::quietAction(OSObject *owner, void *, void *, void *, void *) {
	auto self = OSDynamicCast(ALC292ComboJackCodec, owner);
	if (!self || self->halted)
		return kIOReturnSuccess;
	if (self->ready && !self->standby && gExecuteVerb) {
		self->halted = true;
		self->timer->cancelTimeout();
		bool ok = self->doQuiet();
		self->event("quiet before restart / shut down: %s", ok ? "ok" : "error");
	}
	return kIOReturnSuccess;
}

IOReturn ALC292ComboJackCodec::powerHandler(void *target, void *, UInt32 type, IOService *, void *, vm_size_t) {
	auto self = static_cast<ALC292ComboJackCodec *>(target);
	if (!self)
		return kIOReturnSuccess;
	switch (type) {
		case kIOMessageSystemWillSleep:      // mute, then no jack decisions until the wake message
			if (self->workLoop)
				self->workLoop->runAction(sleepAction, self);
			break;
		case kIOMessageSystemWillNotSleep:   // sleep cancelled
			if (self->workLoop)
				self->workLoop->runAction(notSleepAction, self);
			break;
		case kIOMessageSystemHasPoweredOn:
			// picked up by poll() on the work loop
			self->wakeAt = uptimeMs();
			self->wakeStep = 1;
			self->outCount = 0;
			self->asleep = false;
			break;
		case kIOMessageSystemWillPowerOff:
		case kIOMessageSystemWillRestart:
			if (self->workLoop)
				self->workLoop->runAction(quietAction, self);
			break;
	}
	return kIOReturnSuccess;
}

bool ALC292ComboJackCodec::start(IOService *provider) {
	if (!IOService::start(provider))
		return false;
	if (checkKernelArgument("-alc292combooff")) {
		IOLog("ALC292ComboJack: disabled by -alc292combooff\n");
		return false;
	}
	codec = provider;
	codec->retain();
	workLoop = IOWorkLoop::workLoop();
	if (workLoop)
		timer = IOTimerEventSource::timerEventSource(this, timerFired);
	if (!workLoop || !timer || workLoop->addEventSource(timer) != kIOReturnSuccess) {
		IOLog("ALC292ComboJack: cannot create timer\n");
		OSSafeReleaseNULL(timer);
		OSSafeReleaseNULL(workLoop);
		OSSafeReleaseNULL(codec);
		return false;
	}
	snprintf(detail, sizeof(detail), "not checked yet");
	setProperty("Mode", "starting");
	setProperty("HeadsetState", state);
	pmNotifier = registerPrioritySleepWakeInterest(powerHandler, this);
	instance = this;
	timer->setTimeoutMS(1000);
	registerService();
	IOLog("ALC292ComboJack: started on %s\n", provider->getName());
	return true;
}

void ALC292ComboJackCodec::stop(IOService *provider) {
	if (instance == this)
		instance = nullptr;
	if (pmNotifier) {
		pmNotifier->remove();
		pmNotifier = nullptr;
	}
	if (timer) {
		timer->cancelTimeout();
		if (workLoop)
			workLoop->removeEventSource(timer);
	}
	OSSafeReleaseNULL(timer);
	OSSafeReleaseNULL(workLoop);
	OSSafeReleaseNULL(alcProvider);
	OSSafeReleaseNULL(codec);
	IOService::stop(provider);
}
