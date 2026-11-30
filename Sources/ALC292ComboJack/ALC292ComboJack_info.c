#include <mach/mach_types.h>

extern kern_return_t _start(kmod_info_t *ki, void *data);
extern kern_return_t _stop(kmod_info_t *ki, void *data);
extern kern_return_t ALC292ComboJack_kern_start(kmod_info_t *ki, void *data);
extern kern_return_t ALC292ComboJack_kern_stop(kmod_info_t *ki, void *data);

__attribute__((visibility("default"))) KMOD_EXPLICIT_DECL(local.l450.ALC292ComboJack, "0.2.5", _start, _stop)
__private_extern__ kmod_start_func_t *_realmain = ALC292ComboJack_kern_start;
__private_extern__ kmod_stop_func_t *_antimain = ALC292ComboJack_kern_stop;
__private_extern__ int _kext_apple_cc = __APPLE_CC__;
