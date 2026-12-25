// Configuration-memory fault campaign on the board, with the SEM controller.
//
// Waits for the controller to finish initialising, prints its status report
// (which gives the device's highest linear frame address, MF), then injects
// single-bit errors at random configuration bits, one at a time: enter idle,
// inject, enter observation, and wait for the controller to correct it. A
// small computation runs between injections and is checked, to see whether
// an upset changed the design's behaviour before it was repaired.
//
// Prints one line per injection and a summary:
//   SEM n <lfa> <word> <bit> corrected <clocks> | uncorrectable | none | app
// Run it over the UART at 115,200 baud. In simulation it runs against a
// behavioural SEM model (dv/verilator/sem_model.sv, +sem_model=1).
#include <stdbool.h>
#include <stdint.h>

#include "demo_system.h"
#include "dev_access.h"
#include "protect.h"
#include "sem.h"

#define INJECTIONS 200
#define WAIT_CLOCKS (SYSCLK_FREQ / 2)  // half a second per injection

static void putdec(uint32_t v) {
  char b[11];
  int i = 0;
  do {
    b[i++] = '0' + v % 10;
    v /= 10;
  } while (v);
  while (i) putchar(b[--i]);
}

static bool wait_status(uint32_t mask, uint32_t want, uint32_t clocks) {
  uint32_t t0 = get_mcycle();
  while ((sem_status(SEM_BASE) & mask) != want) {
    if (get_mcycle() - t0 > clocks) return false;
  }
  return true;
}

// Print what the controller says for a while; return MF if it appeared.
static uint32_t read_report(uint32_t clocks) {
  char line[40];
  int n = 0;
  uint32_t mf = 0, t0 = get_mcycle();
  while (get_mcycle() - t0 < clocks) {
    int c = sem_monitor_getc(SEM_BASE);
    if (c < 0) continue;
    putchar(c);
    if (c == '\r' || c == '\n') {
      line[n] = 0;
      if (n >= 4 && line[0] == 'M' && line[1] == 'F') {
        for (int i = 3; i < n; i++) {
          char h = line[i];
          int d = h >= '0' && h <= '9' ? h - '0' : h >= 'A' && h <= 'F' ? h - 'A' + 10 : h >= 'a' && h <= 'f' ? h - 'a' + 10 : -1;
          if (d >= 0) mf = mf * 16 + d;
        }
      }
      n = 0;
    } else if (n < 39) {
      line[n++] = (char)c;
    }
  }
  return mf;
}

// The check computation, in steps of 100 iterations. Between steps the
// SEM counters are polled, so the controller's report is timed to within one
// step even while the computation runs.
static uint32_t app_check(uint32_t c0, uint32_t u0, uint32_t t0, uint32_t *dt) {
  uint32_t x = 1;
  for (int k = 0; k < 10; k++) {
    for (int i = 0; i < 100; i++) x = x * 1103515245u + 12345u;
    if (dt && !*dt && (DEV_READ(SEM_BASE + SEM_CORRECTIONS) != c0 ||
                       DEV_READ(SEM_BASE + SEM_UNCORR) != u0))
      *dt = get_mcycle() - t0;
  }
  return x;
}

static uint32_t rng = 0x1234567;
static uint32_t rnd(void) {
  rng ^= rng << 13;
  rng ^= rng >> 17;
  rng ^= rng << 5;
  return rng;
}

int main(void) {
  puts("sem_campaign: waiting for the SEM controller\n");
  if (!wait_status(SEM_ST_OBSERVATION, SEM_ST_OBSERVATION, 10 * SYSCLK_FREQ)) {
    puts("FAIL sem: no observation state after 10 s, status 0x");
    puthex(sem_status(SEM_BASE));
    putchar('\n');
    return 0;
  }
  uint32_t hb = DEV_READ(SEM_BASE + SEM_HEARTBEATS);
  puts("sem_campaign: observing, heartbeats ");
  putdec(hb);
  putchar('\n');

  // Status report (idle state only), to learn MF.
  sem_command(SEM_BASE, SEM_CMD_ENTER_IDLE);
  if (!wait_status(SEM_ST_ACTIVE, 0, SYSCLK_FREQ)) puts("sem_campaign: did not go idle\n");
  sem_monitor_send(SEM_BASE, "S\r");
  uint32_t mf = read_report(SYSCLK_FREQ / 4);
  puts("\nsem_campaign: MF ");
  puthex(mf);
  putchar('\n');
  if (mf == 0) {
    puts("FAIL sem: no MF in the status report\n");
    return 0;
  }
  sem_command(SEM_BASE, SEM_CMD_ENTER_OBSERVATION);
  wait_status(SEM_ST_OBSERVATION, SEM_ST_OBSERVATION, SYSCLK_FREQ);

  uint32_t golden = app_check(0, 0, 0, 0);
  uint32_t n_corr = 0, n_unc = 0, n_none = 0, n_app = 0;
  for (int k = 0; k < INJECTIONS; k++) {
    uint32_t lfa = rnd() % (mf + 1), word = rnd() % 101, bit = rnd() % 32;
    uint32_t c0 = DEV_READ(SEM_BASE + SEM_CORRECTIONS), u0 = DEV_READ(SEM_BASE + SEM_UNCORR);
    sem_command(SEM_BASE, SEM_CMD_ENTER_IDLE);
    wait_status(SEM_ST_ACTIVE, 0, SYSCLK_FREQ / 10);
    sem_command(SEM_BASE, sem_cmd_inject(lfa, word, bit));
    // PG036: present no command until the last one has completed, which for
    // an injection is status_injection falling again. Wait for it to rise
    // first, or the next command goes in while the injection still runs.
    wait_status(SEM_ST_INJECTION, SEM_ST_INJECTION, SYSCLK_FREQ / 100);
    wait_status(SEM_ST_INJECTION, 0, SYSCLK_FREQ / 10);
    uint32_t t0 = get_mcycle();
    sem_command(SEM_BASE, SEM_CMD_ENTER_OBSERVATION);
    // Clocks from Enter Observation until the controller reported.
    uint32_t dt = 0;
    bool app_bad = app_check(c0, u0, t0, &dt) != golden;
    while (!dt && get_mcycle() - t0 <= WAIT_CLOCKS) {
      if (DEV_READ(SEM_BASE + SEM_CORRECTIONS) != c0 || DEV_READ(SEM_BASE + SEM_UNCORR) != u0)
        dt = get_mcycle() - t0;
    }
    puts("SEM ");
    putdec(k);
    putchar(' ');
    puthex(lfa);
    putchar(' ');
    putdec(word);
    putchar(' ');
    putdec(bit);
    if (DEV_READ(SEM_BASE + SEM_UNCORR) != u0) {
      puts(" uncorrectable");
      n_unc++;
    } else if (DEV_READ(SEM_BASE + SEM_CORRECTIONS) != c0) {
      puts(" corrected ");
      putdec(dt);
      n_corr++;
    } else {
      puts(" none");
      n_none++;
    }
    if (app_bad) {
      puts(" app");
      n_app++;
    }
    putchar('\n');
    read_report(SYSCLK_FREQ / 100);  // drain the controller's own messages
  }
  puts("sem_campaign: injected ");
  putdec(INJECTIONS);
  puts(", corrected ");
  putdec(n_corr);
  puts(", uncorrectable ");
  putdec(n_unc);
  puts(", not seen ");
  putdec(n_none);
  puts(", application wrong ");
  putdec(n_app);
  puts("\nsem_campaign: error counters: SEM corrections ");
  putdec(errcnt_read(FDIR_BASE, ERRCNT_SEM_CORRECTION));
  puts(", SEM uncorrectable ");
  putdec(errcnt_read(FDIR_BASE, ERRCNT_SEM_UNCORRECTABLE));
  putchar('\n');
  return 0;
}
