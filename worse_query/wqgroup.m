#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "wqgroup.h"

// SecTask 私有接口，用 dlsym 取，避免链接报错
typedef void *SecTaskRef;
typedef SecTaskRef (*SecTaskCreateFromSelfFn)(CFAllocatorRef);
typedef CFTypeRef (*SecTaskCopyValueFn)(SecTaskRef, CFStringRef, CFErrorRef *);

const char *wq_auto_group(void) {
    static char buf[512];
    void *h = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW);
    if (!h) return NULL;

    SecTaskCreateFromSelfFn createSelf =
        (SecTaskCreateFromSelfFn)dlsym(h, "SecTaskCreateFromSelf");
    SecTaskCopyValueFn copyValue =
        (SecTaskCopyValueFn)dlsym(h, "SecTaskCopyValueForEntitlement");
    if (!createSelf || !copyValue) return NULL;

    SecTaskRef task = createSelf(kCFAllocatorDefault);
    if (!task) return NULL;

    CFTypeRef v = copyValue(task, CFSTR("com.apple.security.application-groups"), NULL);
    if (v) {
        if (CFGetTypeID(v) == CFArrayGetTypeID() && CFArrayGetCount((CFArrayRef)v) > 0) {
            CFStringRef s = (CFStringRef)CFArrayGetValueAtIndex((CFArrayRef)v, 0);
            if (s && CFStringGetCString(s, buf, sizeof(buf), kCFStringEncodingUTF8)) {
                CFRelease(v);
                CFRelease(task);
                return buf;
            }
        }
        CFRelease(v);
    }
    CFRelease(task);
    return NULL;
}
