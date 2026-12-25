// Fault-injection workload for util/fault_campaign.py (simulation only).
//
// A fixed compute kernel (integer matrix multiply, insertion sort and CRC-32
// over data in RAM, several rounds) ends with one line,
//   FI: RESULT <signature> ALERTS <minor> <major> <bus> <bus errors>
//       <ECC corrected> <ECC uncorrectable> <TMR mismatches> <reloads>
//       <data RAM ECC corrected> <data RAM ECC uncorrectable>
// that the campaign compares with a run without a fault. The system watchdog
// is enabled, so a hang ends in a reset. After a reset by it the program
// prints
//   FI: RESET <cause>
// and runs the kernel again from the start, so the final RESULT shows
// whether it recovered. An exception prints
//   FI: TRAP <mcause>
// and resets the SoC, as flight firmware would. In the triplicated core
// build, a core outvoted during the run is brought back into step before
// the result is printed: the program prints
//   FI: RESYNC
// and resets the SoC, then runs again.
// Output goes through the simulator control block, not the UART, so a run
// takes a few hundred thousand cycles.
#include <stdint.h>

#include "demo_system.h"
#include "dev_access.h"
#include "protect.h"

#define N 12
#define SORT_N 192
#define ROUNDS 3
#define WDT_TIMEOUT 400000

static uint32_t a[N * N], b[N * N], c[N * N];
static uint32_t data[SORT_N];

static void report(void) {
  puts(" ALERTS ");
  puthex(errcnt_read(FDIR_BASE, ERRCNT_ALERT_MINOR));
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_ALERT_MAJOR));
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_ALERT_BUS));
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR));
  for (int n = ERRCNT_ECC_CORRECTED; n <= ERRCNT_RELOAD; n++) {
    putchar(' ');
    puthex(errcnt_read(FDIR_BASE, n));
  }
  for (int n = ERRCNT_DRAM_CORRECTED; n <= ERRCNT_DRAM_UNCORRECTABLE; n++) {
    putchar(' ');
    puthex(errcnt_read(FDIR_BASE, n));
  }
  putchar('\n');
  sim_halt();
  while (1) {
  }
}

void fi_trap(void) __attribute__((interrupt));

void fi_trap(void) {
  puts("FI: TRAP ");
  puthex(get_mcause());
  putchar('\n');
  syswdt_reset(SYSWDT_BASE);
}

static uint32_t crc32(uint32_t crc, const uint32_t *p, int words) {
  for (int i = 0; i < words; i++) {
    crc ^= p[i];
    for (int k = 0; k < 32; k++) crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1));
  }
  return crc;
}

int main(void) {
  uint32_t cause = syswdt_cause(SYSWDT_BASE);
  if (cause != SYSWDT_CAUSE_NONE) {
    puts("FI: RESET ");
    puthex(cause);
    putchar('\n');
    syswdt_clear_cause(SYSWDT_BASE);
  }
  install_exception_handler(0, &fi_trap);
  syswdt_start(SYSWDT_BASE, WDT_TIMEOUT);  // ignored if already enabled
  syswdt_kick(SYSWDT_BASE);

  uint32_t seed = 12345, sig = 0xFFFFFFFFu;
  for (int r = 0; r < ROUNDS; r++) {
    for (int i = 0; i < N * N; i++) {
      seed = seed * 1103515245u + 12345u;
      a[i] = seed >> 20;
      seed = seed * 1103515245u + 12345u;
      b[i] = seed >> 20;
    }
    for (int i = 0; i < SORT_N; i++) {
      seed = seed * 1103515245u + 12345u;
      data[i] = seed;
    }
    syswdt_kick(SYSWDT_BASE);

    for (int i = 0; i < N; i++) {
      for (int j = 0; j < N; j++) {
        uint32_t s = 0;
        for (int k = 0; k < N; k++) s += a[i * N + k] * b[k * N + j];
        c[i * N + j] = s;
      }
    }
    syswdt_kick(SYSWDT_BASE);

    for (int i = 1; i < SORT_N; i++) {
      uint32_t v = data[i];
      int j = i - 1;
      while (j >= 0 && data[j] > v) {
        data[j + 1] = data[j];
        j--;
      }
      data[j + 1] = v;
    }
    syswdt_kick(SYSWDT_BASE);

    sig = crc32(sig, c, N * N);
    sig = crc32(sig, data, SORT_N);
  }

  // A safe point: if a core was outvoted, reset now rather than at the
  // system watchdog's resync deadline.
  if (syswdt_resync_pending(SYSWDT_BASE)) {
    puts("FI: RESYNC\n");
    syswdt_reset(SYSWDT_BASE);
  }

  puts("FI: RESULT ");
  puthex(sig);
  report();
  return 0;
}
