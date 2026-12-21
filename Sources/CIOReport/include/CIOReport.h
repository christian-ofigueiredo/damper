#ifndef CIOREPORT_H
#define CIOREPORT_H

#include <stdbool.h>
#include <stdint.h>
#include "CSMC.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DamperIOReportHandle DamperIOReportHandle;

typedef struct {
    char group[64];
    char name[96];
    char unit[32];
    int64_t raw_value;
    double joules;
    double watts;
} DamperIOReportChannel;

typedef struct {
    bool available;
    double elapsed_seconds;
    double cpu_watts;
    double gpu_watts;
    double ane_watts;
    double dram_watts;
    double total_watts;
    int32_t total_channels_seen;
    int32_t channel_count;
    DamperIOReportChannel channels[256];
} DamperIOReportSample;

/// Creates a rootless IOReport subscription for the "Energy Model" channel group.
/// Returns NULL if libIOReport is unavailable or no channels match.
DamperIOReportHandle *damper_ioreport_create(void);

/// Takes a baseline sample (call once before the first delta read).
bool damper_ioreport_reset(DamperIOReportHandle *handle);

/// Takes a new sample and computes delta energy / power since the previous sample.
DamperIOReportSample damper_ioreport_sample(DamperIOReportHandle *handle);

/// Releases all CoreFoundation resources held by the handle.
void damper_ioreport_destroy(DamperIOReportHandle *handle);

#ifdef __cplusplus
}
#endif

#endif /* CIOREPORT_H */
