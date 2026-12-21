#include "CSMC.h"

#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} SMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} SMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} SMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    SMCKeyData_vers_t vers;
    SMCKeyData_pLimitData_t pLimitData;
    SMCKeyData_keyInfo_t keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData_t;

_Static_assert(sizeof(SMCKeyData_t) == 80, "SMCKeyData_t must be exactly 80 bytes for AppleSMC ABI");

struct DamperSMCHandle {
    io_connect_t conn;
};

static uint32_t str_to_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24)
         | ((uint32_t)(uint8_t)s[1] << 16)
         | ((uint32_t)(uint8_t)s[2] << 8)
         | ((uint32_t)(uint8_t)s[3]);
}

static void fourcc_to_str(uint32_t code, char out[5]) {
    out[0] = (char)((code >> 24) & 0xFF);
    out[1] = (char)((code >> 16) & 0xFF);
    out[2] = (char)((code >> 8) & 0xFF);
    out[3] = (char)(code & 0xFF);
    out[4] = '\0';
}

DamperSMCHandle *damper_smc_open(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (svc == IO_OBJECT_NULL) return NULL;

    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS || conn == 0) return NULL;

    DamperSMCHandle *h = (DamperSMCHandle *)calloc(1, sizeof(DamperSMCHandle));
    if (!h) {
        IOServiceClose(conn);
        return NULL;
    }
    h->conn = conn;
    return h;
}

DamperSMCReading damper_smc_read_key(DamperSMCHandle *h, const char *key4) {
    DamperSMCReading out;
    memset(&out, 0, sizeof(out));
    if (!h || h->conn == 0 || !key4 || strlen(key4) != 4) return out;
    memcpy(out.key, key4, 4);

    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    uint32_t code = str_to_fourcc(key4);
    input.key = code;
    input.data8 = 9; // kSMCGetKeyInfo

    size_t outSize = sizeof(SMCKeyData_t);
    kern_return_t kr = IOConnectCallStructMethod(h->conn, 2, &input, sizeof(input), &output, &outSize);
    if (kr != KERN_SUCCESS || output.result != 0 || output.keyInfo.dataSize == 0) {
        return out;
    }

    uint32_t dataSize = output.keyInfo.dataSize;
    uint32_t dataType = output.keyInfo.dataType;
    out.data_size = dataSize;
    fourcc_to_str(dataType, out.data_type);

    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));
    input.key = code;
    input.keyInfo.dataSize = dataSize;
    input.data8 = 5; // kSMCReadKey

    outSize = sizeof(SMCKeyData_t);
    kr = IOConnectCallStructMethod(h->conn, 2, &input, sizeof(input), &output, &outSize);
    if (kr != KERN_SUCCESS || output.result != 0) {
        return out;
    }

    if (strcmp(out.data_type, "flt ") == 0 && dataSize == 4) {
        float f = 0.0f;
        memcpy(&f, output.bytes, 4);
        out.value = (double)f;
        out.ok = true;
    } else if (strcmp(out.data_type, "sp78") == 0 && dataSize == 2) {
        int16_t raw = (int16_t)(((uint16_t)output.bytes[0] << 8) | output.bytes[1]);
        out.value = (double)raw / 256.0;
        out.ok = true;
    } else if (strcmp(out.data_type, "fpe2") == 0 && dataSize == 2) {
        uint16_t raw = ((uint16_t)output.bytes[0] << 8) | output.bytes[1];
        out.value = (double)raw / 4.0;
        out.ok = true;
    } else if (strcmp(out.data_type, "ioft") == 0 && dataSize == 8) {
        // IOFixed / 64-bit Q48.16 used on some newer Apple Silicon keys
        int64_t raw = 0;
        memcpy(&raw, output.bytes, 8);
        out.value = (double)raw / 65536.0;
        out.ok = true;
    }

    return out;
}

void damper_smc_close(DamperSMCHandle *h) {
    if (!h) return;
    if (h->conn != 0) IOServiceClose(h->conn);
    free(h);
}
