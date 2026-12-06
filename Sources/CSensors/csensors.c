#include "CSensors.h"
#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <string.h>

// ===== IOReport (private, libIOReport.dylib) ================================
typedef struct IOReportSubscription *IOReportSubscriptionRef;
extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup, uint64_t a, uint64_t b, uint64_t c);
extern CFDictionaryRef IOReportCopyAllChannels(uint64_t a, uint64_t b);
extern void IOReportMergeChannels(CFDictionaryRef a, CFDictionaryRef b, CFTypeRef c);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *a, CFMutableDictionaryRef desired, CFMutableDictionaryRef *subbed, uint64_t channel_id, CFTypeRef b);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef sub, CFMutableDictionaryRef subbed, CFTypeRef a);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef prev, CFDictionaryRef cur, CFTypeRef a);
extern CFStringRef IOReportChannelGetGroup(CFDictionaryRef ch);
extern CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef ch);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef ch);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef ch);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef ch, int32_t idx);
extern int32_t IOReportStateGetCount(CFDictionaryRef ch);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef ch, int32_t idx);
extern int64_t IOReportStateGetResidency(CFDictionaryRef ch, int32_t idx);

struct CSIOReport {
    IOReportSubscriptionRef sub;
    CFMutableDictionaryRef subbed;
    CFMutableDictionaryRef channels;
};

CSIOReport *csior_create(void) {
    CFDictionaryRef energy = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
    CFDictionaryRef cpu = IOReportCopyChannelsInGroup(CFSTR("CPU Stats"), CFSTR("CPU Core Performance States"), 0, 0, 0);
    CFDictionaryRef gpu = IOReportCopyChannelsInGroup(CFSTR("GPU Stats"), CFSTR("GPU Performance States"), 0, 0, 0);
    CFDictionaryRef first = energy ? energy : (cpu ? cpu : gpu);
    if (!first) return NULL;
    CFMutableDictionaryRef merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, first);
    if (cpu && cpu != first) IOReportMergeChannels(merged, cpu, NULL);
    if (gpu && gpu != first) IOReportMergeChannels(merged, gpu, NULL);
    if (energy) CFRelease(energy);
    if (cpu) CFRelease(cpu);
    if (gpu) CFRelease(gpu);

    CFMutableDictionaryRef subbed = NULL;
    IOReportSubscriptionRef sub = IOReportCreateSubscription(NULL, merged, &subbed, 0, NULL);
    if (!sub || !subbed) {
        CFRelease(merged);
        return NULL;
    }
    CSIOReport *r = calloc(1, sizeof(CSIOReport));
    r->sub = sub;
    r->subbed = subbed;
    r->channels = merged;
    return r;
}

void csior_destroy(CSIOReport *r) {
    if (!r) return;
    if (r->subbed) CFRelease(r->subbed);
    if (r->channels) CFRelease(r->channels);
    if (r->sub) CFRelease((CFTypeRef)r->sub);
    free(r);
}

CFDictionaryRef csior_sample(CSIOReport *r) {
    if (!r) return NULL;
    return IOReportCreateSamples(r->sub, r->channels, NULL);
}

static void cs_set_str(CFMutableDictionaryRef d, CFStringRef key, CFStringRef value) {
    if (value) CFDictionarySetValue(d, key, value);
}

static CFArrayRef cs_flatten(CFDictionaryRef sample, bool namesOnly) {
    CFMutableArrayRef out = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    CFArrayRef chans = CFDictionaryGetValue(sample, CFSTR("IOReportChannels"));
    if (!chans || CFGetTypeID(chans) != CFArrayGetTypeID()) return out;
    CFIndex n = CFArrayGetCount(chans);
    for (CFIndex i = 0; i < n; i++) {
        CFDictionaryRef ch = CFArrayGetValueAtIndex(chans, i);
        if (!ch || CFGetTypeID(ch) != CFDictionaryGetTypeID()) continue;
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        cs_set_str(d, CFSTR("group"), IOReportChannelGetGroup(ch));
        cs_set_str(d, CFSTR("subgroup"), IOReportChannelGetSubGroup(ch));
        cs_set_str(d, CFSTR("channel"), IOReportChannelGetChannelName(ch));
        cs_set_str(d, CFSTR("unit"), IOReportChannelGetUnitLabel(ch));
        if (!namesOnly) {
            int32_t states = IOReportStateGetCount(ch);
            if (states > 0 && states < 512) {
                CFMutableArrayRef arr = CFArrayCreateMutable(kCFAllocatorDefault, states, &kCFTypeArrayCallBacks);
                for (int32_t s = 0; s < states; s++) {
                    CFMutableDictionaryRef sd = CFDictionaryCreateMutable(kCFAllocatorDefault, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
                    cs_set_str(sd, CFSTR("name"), IOReportStateGetNameForIndex(ch, s));
                    int64_t res = IOReportStateGetResidency(ch, s);
                    CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &res);
                    CFDictionarySetValue(sd, CFSTR("residency"), num);
                    CFRelease(num);
                    CFArrayAppendValue(arr, sd);
                    CFRelease(sd);
                }
                CFDictionarySetValue(d, CFSTR("states"), arr);
                CFRelease(arr);
            } else {
                int64_t v = IOReportSimpleGetIntegerValue(ch, 0);
                CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &v);
                CFDictionarySetValue(d, CFSTR("value"), num);
                CFRelease(num);
            }
        }
        CFArrayAppendValue(out, d);
        CFRelease(d);
    }
    return out;
}

CFArrayRef csior_delta(CFDictionaryRef prev, CFDictionaryRef cur) {
    if (!prev || !cur) return NULL;
    CFDictionaryRef delta = IOReportCreateSamplesDelta(prev, cur, NULL);
    if (!delta) return NULL;
    CFArrayRef out = cs_flatten(delta, false);
    CFRelease(delta);
    return out;
}

CFArrayRef csior_copy_all_channel_names(void) {
    CFDictionaryRef all = IOReportCopyAllChannels(0, 0);
    if (!all) return NULL;
    CFArrayRef out = cs_flatten(all, true);
    CFRelease(all);
    return out;
}

// ===== IOHID temperature sensors (private parts of IOKit.framework) =========
typedef struct __IOHIDEvent *CSHIDEventRef;
typedef struct __IOHIDServiceClient *CSHIDServiceClientRef;
typedef struct __IOHIDEventSystemClient *CSHIDEventSystemClientRef;
extern CSHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(CSHIDEventSystemClientRef client, CFDictionaryRef match);
extern CFArrayRef IOHIDEventSystemClientCopyServices(CSHIDEventSystemClientRef client);
extern CSHIDEventRef IOHIDServiceClientCopyEvent(CSHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
extern CFTypeRef IOHIDServiceClientCopyProperty(CSHIDServiceClientRef service, CFStringRef key);
extern double IOHIDEventGetFloatValue(CSHIDEventRef event, int32_t field);

#define CS_HID_EVENT_TEMPERATURE 15
#define CS_HID_FIELD_TEMPERATURE (CS_HID_EVENT_TEMPERATURE << 16)

CFArrayRef cshid_copy_temperatures(void) {
    static CSHIDEventSystemClientRef client = NULL;
    CFMutableArrayRef out = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    if (!client) {
        client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (!client) return out;
        int page = 0xff00, usage = 5;
        CFNumberRef p = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
        CFNumberRef u = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
        const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
        const void *vals[] = {p, u};
        CFDictionaryRef match = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        IOHIDEventSystemClientSetMatching(client, match);
        CFRelease(match);
        CFRelease(p);
        CFRelease(u);
    }
    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    if (!services) return out;
    CFIndex n = CFArrayGetCount(services);
    for (CFIndex i = 0; i < n; i++) {
        CSHIDServiceClientRef svc = (CSHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        if (!svc) continue;
        CFTypeRef name = IOHIDServiceClientCopyProperty(svc, CFSTR("Product"));
        CSHIDEventRef ev = IOHIDServiceClientCopyEvent(svc, CS_HID_EVENT_TEMPERATURE, 0, 0);
        if (name && ev && CFGetTypeID(name) == CFStringGetTypeID()) {
            double v = IOHIDEventGetFloatValue(ev, CS_HID_FIELD_TEMPERATURE);
            CFNumberRef num = CFNumberCreate(kCFAllocatorDefault, kCFNumberDoubleType, &v);
            const void *keys[] = {CFSTR("name"), CFSTR("value")};
            const void *vals[] = {name, num};
            CFDictionaryRef d = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            CFArrayAppendValue(out, d);
            CFRelease(d);
            CFRelease(num);
        }
        if (ev) CFRelease((CFTypeRef)ev);
        if (name) CFRelease(name);
    }
    CFRelease(services);
    return out;
}

// ===== AppleSMC =============================================================
typedef struct { char major, minor, build, reserved[1]; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; char dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    unsigned char bytes[32];
} SMCKeyData;

enum { kSMCUserClientOpen = 0, kSMCHandleYPCEvent = 2 };
enum { kSMCReadBytes = 5, kSMCWriteBytes = 6, kSMCGetKeyFromIndex = 8, kSMCReadKeyInfo = 9 };

uint32_t cssmc_open(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return 0;
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    return kr == KERN_SUCCESS ? conn : 0;
}

void cssmc_close(uint32_t conn) {
    if (conn) IOServiceClose(conn);
}

static bool smc_call(uint32_t conn, SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    kern_return_t kr = IOConnectCallStructMethod(conn, kSMCHandleYPCEvent, in, sizeof(SMCKeyData), out, &outSize);
    return kr == KERN_SUCCESS && out->result == 0;
}

bool cssmc_read(uint32_t conn, uint32_t key, CSSMCValue *out) {
    if (!conn || !out) return false;
    SMCKeyData in, res;
    memset(&in, 0, sizeof(in));
    memset(&res, 0, sizeof(res));
    in.key = key;
    in.data8 = kSMCReadKeyInfo;
    if (!smc_call(conn, &in, &res)) return false;
    uint32_t size = res.keyInfo.dataSize;
    uint32_t type = res.keyInfo.dataType;
    if (size == 0 || size > 32) return false;
    memset(&in, 0, sizeof(in));
    in.key = key;
    in.keyInfo.dataSize = size;
    in.data8 = kSMCReadBytes;
    memset(&res, 0, sizeof(res));
    if (!smc_call(conn, &in, &res)) return false;
    out->key = key;
    out->type = type;
    out->size = size;
    memcpy(out->bytes, res.bytes, 32);
    return true;
}

uint32_t cssmc_key_at_index(uint32_t conn, uint32_t index) {
    if (!conn) return 0;
    SMCKeyData in, res;
    memset(&in, 0, sizeof(in));
    memset(&res, 0, sizeof(res));
    in.data8 = kSMCGetKeyFromIndex;
    in.data32 = index;
    if (!smc_call(conn, &in, &res)) return 0;
    return res.key;
}

bool cssmc_write(uint32_t conn, uint32_t key, const uint8_t *bytes, uint32_t size) {
    if (!conn || !bytes || size == 0 || size > 32) return false;
    SMCKeyData in, res;
    memset(&in, 0, sizeof(in));
    memset(&res, 0, sizeof(res));
    in.key = key;
    in.data8 = kSMCReadKeyInfo;
    if (!smc_call(conn, &in, &res)) return false;
    if (res.keyInfo.dataSize != size) return false;
    memset(&in, 0, sizeof(in));
    in.key = key;
    in.keyInfo.dataSize = size;
    in.data8 = kSMCWriteBytes;
    memcpy(in.bytes, bytes, size);
    memset(&res, 0, sizeof(res));
    return smc_call(conn, &in, &res);
}
