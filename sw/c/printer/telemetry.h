// Telemetry to the host (doc/chip-printer-spec.md, section 6): one record
// per line, comma-separated, a type tag and then the time in milliseconds
// since reset.
#ifndef PRINTER_TELEMETRY_H_
#define PRINTER_TELEMETRY_H_

#include <stdint.h>

uint64_t cycles64(void);
uint32_t time_ms(void);

// Writing a record: tel_begin('T'), then fields, then tel_end().
void tel_begin(char tag);
void tel_int(int32_t v);
void tel_tenths(int32_t v);  // v / 10 with one decimal
void tel_milli(int32_t v);   // v / 1000 with three decimals
void tel_str(const char *s);
void tel_end(void);

// Plain output, for answers to the host.
void out_int(int32_t v);
void out_tenths(int32_t v);
void out_milli(int32_t v);

// The E record: the error counters, then the system watchdog's RESETS and
// CAUSE.
void tel_errors(void);

#endif  // PRINTER_TELEMETRY_H_
