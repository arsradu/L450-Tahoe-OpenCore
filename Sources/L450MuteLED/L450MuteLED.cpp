// L450MuteLED - lets user space switch the ThinkPad L450 F1 (speaker mute) LED.
// Attaches to the HKEY ACPI device (LEN0068) and calls HKEY.SSMS(0/1) from the DSDT, which sets the
// F1LD GPIO and stores the state in the BIOS (AUDC), so ZWAK restores it after sleep.
// User space:  IORegistryEntrySetCFProperty(<L450MuteLED service>, "MuteLED", kCFBooleanTrue/False)
#include <IOKit/IOService.h>
#include <IOKit/acpi/IOACPIPlatformDevice.h>
#include <libkern/c++/OSBoolean.h>
#include <libkern/c++/OSNumber.h>

class L450MuteLED : public IOService {
    OSDeclareDefaultStructors(L450MuteLED)
    IOACPIPlatformDevice *hkey = nullptr;
    IOReturn setLED(bool on);
public:
    bool start(IOService *provider) override;
    IOReturn setProperties(OSObject *properties) override;
};

OSDefineMetaClassAndStructors(L450MuteLED, IOService)

bool L450MuteLED::start(IOService *provider) {
    if (!IOService::start(provider)) return false;
    hkey = OSDynamicCast(IOACPIPlatformDevice, provider);
    if (!hkey || hkey->validateObject("SSMS") != kIOReturnSuccess) {
        IOLog("L450MuteLED: HKEY.SSMS not found, not starting\n");
        return false;
    }
    setProperty("MuteLED", false);
    registerService();   // makes it findable with IOServiceMatching("L450MuteLED")
    IOLog("L450MuteLED: started\n");
    return true;
}

IOReturn L450MuteLED::setLED(bool on) {
    OSNumber *arg = OSNumber::withNumber(on ? 1ULL : 0ULL, 32);
    if (!arg) return kIOReturnNoMemory;
    OSObject *params[1] = { arg };
    UInt32 result = 0;
    IOReturn r = hkey->evaluateInteger("SSMS", &result, params, 1);
    arg->release();
    if (r == kIOReturnSuccess) setProperty("MuteLED", on);
    return r;
}

IOReturn L450MuteLED::setProperties(OSObject *properties) {
    OSDictionary *dict = OSDynamicCast(OSDictionary, properties);
    if (!dict) return kIOReturnBadArgument;
    OSBoolean *b = OSDynamicCast(OSBoolean, dict->getObject("MuteLED"));
    if (!b) return kIOReturnUnsupported;
    return setLED(b->isTrue());
}
