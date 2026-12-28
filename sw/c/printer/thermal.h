// Heater control and thermal protection: the hot end from two MAX6675
// thermocouples at 4 Hz, bed and chamber from NTC thermistors at 1 Hz, PI
// control with anti-windup, and the firmware checks of
// doc/chip-printer-spec.md section 5 (open or disagreeing sensors,
// temperature not rising while heating, falling while holding, or above the
// limit). The hardware interlock and watchdogs act whatever this code does.
#ifndef PRINTER_THERMAL_H_
#define PRINTER_THERMAL_H_

#include <stdint.h>

enum { HEATER_HOT, HEATER_BED, HEATER_CHAMBER, HEATERS };

void thermal_init(void);

// Runs the control loops when due, kicks the heater watchdog, writes the T
// and E records. Call it from every wait loop.
void thermal_service(void);

// Set point in whole degrees; 0 turns the heater off. Returns -1 above the
// heater's limit.
int thermal_set(int heater, int32_t celsius);

int32_t thermal_target(int heater);   // degrees
int32_t thermal_temp(int heater);     // tenths of a degree, -1 before a reading

// Non-zero once the heater has been within BAND_C of its set point for
// SETTLE_S; also non-zero for a heater that is off.
int thermal_settled(int heater);

// Every heater off for good (until reset): set points cleared, outputs low.
void thermal_shutdown(void);

// Plant seconds since start, counted by the 1 Hz loop.
uint32_t thermal_seconds(void);

#endif  // PRINTER_THERMAL_H_
