#include "CIOReport.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <mach/mach_time.h>
#include <stdlib.h>
#include <string.h>

typedef void *IOReportSubscriptionRef;
typedef int (^IOReportIterateBlock)(CFDictionaryRef channel);

typedef CFDictionaryRef (*IOReportCopyChannelsInGroupFn)(CFStringRef group, CFStringRef subgroup, uint64_t a, uint64_t b, uint64_t c);
typedef IOReportSubscriptionRef (*IOReportCreateSubscriptionFn)(void *a, CFMutableDictionaryRef desiredChannels, CFMutableDictionaryRef *subbedChannels, uint64_t channel_id, CFTypeRef b);
typedef CFDictionaryRef (*IOReportCreateSamplesFn)(IOReportSubscriptionRef sub, CFMutableDictionaryRef subbedChannels, CFTypeRef a);
typedef CFDictionaryRef (*IOReportCreateSamplesDeltaFn)(CFDictionaryRef prev, CFDictionaryRef curr, CFTypeRef a);
typedef void (*IOReportIterateFn)(CFDictionaryRef samples, IOReportIterateBlock block);
typedef CFStringRef (*IOReportChannelGetGroupFn)(CFDictionaryRef channel);
typedef CFStringRef (*IOReportChannelGetChannelNameFn)(CFDictionaryRef channel);
typedef CFStringRef (*IOReportChannelGetUnitLabelFn)(CFDictionaryRef channel);
typedef int64_t (*IOReportSimpleGetIntegerValueFn)(CFDictionaryRef channel, int32_t idx);

struct DamperIOReportHandle {
    void *dylib;
    IOReportCopyChannelsInGroupFn copyChannelsInGroup;
    IOReportCreateSubscriptionFn createSubscription;
    IOReportCreateSamplesFn createSamples;
    IOReportCreateSamplesDeltaFn createSamplesDelta;
    IOReportIterateFn iterate;
    IOReportChannelGetGroupFn getGroup;
    IOReportChannelGetChannelNameFn getChannelName;
    IOReportChannelGetUnitLabelFn getUnitLabel;
    IOReportSimpleGetIntegerValueFn getSimpleInt;

    IOReportSubscriptionRef subscription;
    CFMutableDictionaryRef subbedChannels;
    CFDictionaryRef prevSample;
    uint64_t prevTimeNs;
    mach_timebase_info_data_t timebase;
};

static uint64_t monotonic_ns(mach_timebase_info_data_t tb) {
    uint64_t t = mach_absolute_time();
    return (uint64_t)(((__uint128_t)t * tb.numer) / tb.denom);
}

static void copy_cfstring(CFStringRef str, char *buf, size_t buf_len) {
    if (!buf || buf_len == 0) return;
    buf[0] = '\0';
    if (!str) return;
    CFStringGetCString(str, buf, (CFIndex)buf_len, kCFStringEncodingUTF8);
}

static double unit_to_joules(int64_t value, const char *unit) {
    if (value <= 0 || !unit) return 0.0;
    // Trim leading/trailing spaces if any.
    while (*unit == ' ') unit++;
    if (strncmp(unit, "nJ", 2) == 0) return (double)value * 1e-9;
    if (strncmp(unit, "uJ", 2) == 0 || strncmp(unit, "µJ", 3) == 0 || strncmp(unit, "\xC2\xB5J", 3) == 0) {
        return (double)value * 1e-6;
    }
    if (strncmp(unit, "mJ", 2) == 0) return (double)value * 1e-3;
    if (strcmp(unit, "J") == 0) return (double)value;
    return 0.0;
}

DamperIOReportHandle *damper_ioreport_create(void) {
    void *dylib = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
    if (!dylib) return NULL;

    DamperIOReportHandle *h = (DamperIOReportHandle *)calloc(1, sizeof(DamperIOReportHandle));
    if (!h) {
        dlclose(dylib);
        return NULL;
    }

    h->dylib = dylib;
    h->copyChannelsInGroup = (IOReportCopyChannelsInGroupFn)dlsym(dylib, "IOReportCopyChannelsInGroup");
    h->createSubscription = (IOReportCreateSubscriptionFn)dlsym(dylib, "IOReportCreateSubscription");
    h->createSamples = (IOReportCreateSamplesFn)dlsym(dylib, "IOReportCreateSamples");
    h->createSamplesDelta = (IOReportCreateSamplesDeltaFn)dlsym(dylib, "IOReportCreateSamplesDelta");
    h->iterate = (IOReportIterateFn)dlsym(dylib, "IOReportIterate");
    h->getGroup = (IOReportChannelGetGroupFn)dlsym(dylib, "IOReportChannelGetGroup");
    h->getChannelName = (IOReportChannelGetChannelNameFn)dlsym(dylib, "IOReportChannelGetChannelName");
    h->getUnitLabel = (IOReportChannelGetUnitLabelFn)dlsym(dylib, "IOReportChannelGetUnitLabel");
    h->getSimpleInt = (IOReportSimpleGetIntegerValueFn)dlsym(dylib, "IOReportSimpleGetIntegerValue");

    if (!h->copyChannelsInGroup || !h->createSubscription || !h->createSamples ||
        !h->createSamplesDelta || !h->iterate || !h->getGroup ||
        !h->getChannelName || !h->getUnitLabel || !h->getSimpleInt) {
        damper_ioreport_destroy(h);
        return NULL;
    }

    mach_timebase_info(&h->timebase);

    CFDictionaryRef channels = h->copyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (!channels) {
        damper_ioreport_destroy(h);
        return NULL;
    }

    CFMutableDictionaryRef mutableChannels = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channels);
    CFRelease(channels);
    if (!mutableChannels) {
        damper_ioreport_destroy(h);
        return NULL;
    }

    CFMutableDictionaryRef subbed = NULL;
    h->subscription = h->createSubscription(NULL, mutableChannels, &subbed, 0, NULL);
    CFRelease(mutableChannels);

    if (!h->subscription || !subbed) {
        if (subbed) CFRelease(subbed);
        damper_ioreport_destroy(h);
        return NULL;
    }

    h->subbedChannels = subbed;
    damper_ioreport_reset(h);
    return h;
}

bool damper_ioreport_reset(DamperIOReportHandle *h) {
    if (!h || !h->subscription || !h->subbedChannels) return false;
    if (h->prevSample) {
        CFRelease(h->prevSample);
        h->prevSample = NULL;
    }
    h->prevSample = h->createSamples(h->subscription, h->subbedChannels, NULL);
    h->prevTimeNs = monotonic_ns(h->timebase);
    return h->prevSample != NULL;
}

DamperIOReportSample damper_ioreport_sample(DamperIOReportHandle *h) {
    DamperIOReportSample out;
    memset(&out, 0, sizeof(out));
    if (!h || !h->subscription || !h->subbedChannels) return out;

    CFDictionaryRef curr = h->createSamples(h->subscription, h->subbedChannels, NULL);
    uint64_t nowNs = monotonic_ns(h->timebase);
    if (!curr) return out;

    if (!h->prevSample) {
        h->prevSample = curr;
        h->prevTimeNs = nowNs;
        return out;
    }

    double dt = (double)(nowNs - h->prevTimeNs) * 1e-9;
    if (dt <= 0.001) {
        CFRelease(curr);
        return out;
    }

    CFDictionaryRef delta = h->createSamplesDelta(h->prevSample, curr, NULL);
    CFRelease(h->prevSample);
    h->prevSample = curr;
    h->prevTimeNs = nowNs;

    if (!delta) return out;

    out.available = true;
    out.elapsed_seconds = dt;

    __block DamperIOReportSample *outPtr = &out;
    __block double cpuW = 0.0;
    __block double gpuW = 0.0;
    __block double aneW = 0.0;
    __block double dramW = 0.0;
    __block double otherKnownW = 0.0;
    __block bool sawDirectCpuEnergy = false;

    h->iterate(delta, ^int(CFDictionaryRef ch) {
        char group[64];
        char name[96];
        char unit[32];
        copy_cfstring(h->getGroup(ch), group, sizeof(group));
        copy_cfstring(h->getChannelName(ch), name, sizeof(name));
        copy_cfstring(h->getUnitLabel(ch), unit, sizeof(unit));

        int64_t val = h->getSimpleInt(ch, 0);
        double joules = unit_to_joules(val, unit);
        double watts = joules / dt;

        outPtr->total_channels_seen++;
        // Prioritize recording non-zero channels so we never drop active energy rails.
        if ((val > 0 || outPtr->channel_count < 64) && outPtr->channel_count < 256) {
            DamperIOReportChannel *slot = &outPtr->channels[outPtr->channel_count++];
            strncpy(slot->group, group, sizeof(slot->group) - 1);
            strncpy(slot->name, name, sizeof(slot->name) - 1);
            strncpy(slot->unit, unit, sizeof(slot->unit) - 1);
            slot->raw_value = val;
            slot->joules = joules;
            slot->watts = watts;
        }

        if (strcmp(name, "CPU Energy") == 0) {
            cpuW += watts;
            sawDirectCpuEnergy = true;
        } else if (strcmp(name, "GPU Energy") == 0) {
            gpuW += watts;
        } else if (strncmp(name, "ANE", 3) == 0 && joules > 0.0) {
            aneW += watts;
        } else if (strcmp(name, "DRAM") == 0 || strncmp(name, "DRAM", 4) == 0) {
            if (joules > 0.0) dramW += watts;
        } else if (strcmp(name, "GPU SRAM") == 0 || strcmp(name, "CPU SRAM") == 0) {
            otherKnownW += watts;
        }
        return 0;
    });

    // If a SoC exposes per-cluster CPU channels without a top-level "CPU Energy", sum ECPU/PCPU.
    if (!sawDirectCpuEnergy) {
        for (int32_t i = 0; i < out.channel_count; i++) {
            const char *n = out.channels[i].name;
            if (strncmp(n, "ECPU", 4) == 0 || strncmp(n, "PCPU", 4) == 0) {
                cpuW += out.channels[i].watts;
            }
        }
    }

    CFRelease(delta);

    out.cpu_watts = cpuW;
    out.gpu_watts = gpuW;
    out.ane_watts = aneW;
    out.dram_watts = dramW;
    out.total_watts = cpuW + gpuW + aneW + dramW + otherKnownW;
    return out;
}

void damper_ioreport_destroy(DamperIOReportHandle *h) {
    if (!h) return;
    if (h->prevSample) CFRelease(h->prevSample);
    if (h->subbedChannels) CFRelease(h->subbedChannels);
    if (h->subscription) CFRelease(h->subscription);
    if (h->dylib) dlclose(h->dylib);
    free(h);
}
