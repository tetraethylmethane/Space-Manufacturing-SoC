// Shared by the printer firmware's modules.
#ifndef PRINTER_PRINTER_H_
#define PRINTER_PRINTER_H_

// Keeps everything that must run while the firmware waits: the control
// loops (which kick the heater watchdog) and the system watchdog. Every wait
// loop calls it; nothing that waits may skip it.
void service(void);

#endif  // PRINTER_PRINTER_H_
