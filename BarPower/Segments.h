#ifndef BP_SEGMENTS_H
#define BP_SEGMENTS_H
#include <stdint.h>
// Four whole digits, decimal lamp and two fractional digits. Returns
// hundredths of one kWh, or -1 if geometry or segment contrast is ambiguous.
int32_t BPReadDisplay(const uint8_t *rgba, int32_t width, int32_t height);
#endif
