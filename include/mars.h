#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
uint32_t mars_abi_version(void);
uint8_t mars_pressure(uint64_t bytes);
#ifdef __cplusplus
}
#endif
