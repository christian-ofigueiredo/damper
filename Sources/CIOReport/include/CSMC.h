#ifndef CSMC_H
#define CSMC_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DamperSMCHandle DamperSMCHandle;

typedef struct {
    char key[5];
    char data_type[5];
    uint32_t data_size;
    double value;
    bool ok;
} DamperSMCReading;

DamperSMCHandle *damper_smc_open(void);
DamperSMCReading damper_smc_read_key(DamperSMCHandle *handle, const char *key4);
void damper_smc_close(DamperSMCHandle *handle);

#ifdef __cplusplus
}
#endif

#endif /* CSMC_H */
