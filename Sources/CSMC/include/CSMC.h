// Memory layout used by the AppleSMC user client. 80 bytes in total.
#ifndef CSMC_H
#define CSMC_H

#include <stdint.h>

typedef struct {
    uint8_t major, minor, build, reserved;
    uint16_t release;
} CSMCVersion;

typedef struct {
    uint16_t version, length;
    uint32_t cpuPLimit, gpuPLimit, memPLimit;
} CSMCPowerLimits;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t dataAttributes;
} CSMCKeyInfo;

typedef struct {
    uint32_t key;
    CSMCVersion version;
    CSMCPowerLimits powerLimits;
    CSMCKeyInfo keyInfo;
    uint8_t result;
    uint8_t status;
    uint8_t command;
    uint32_t index;
    uint8_t bytes[32];
} CSMCParam;

_Static_assert(sizeof(CSMCParam) == 80, "AppleSMC expects an 80 byte structure");

#endif
