// Program reload test (simulation). Run with this program's own image in the
// flash model (util/run_reload_test.sh). It damages its own RAM image (a
// table and the code of a function), has the system watchdog reset the SoC
// with a bad kick, and after the restart checks that the image loader put
// both back from flash.
#include <stdbool.h>
#include <stdint.h>

#include "demo_system.h"
#include "dev_access.h"
#include "protect.h"

#define N 64
static const uint32_t table[N] = {
#define T(i) (0x9E3779B9u * (i + 1))
    T(0),  T(1),  T(2),  T(3),  T(4),  T(5),  T(6),  T(7),  T(8),  T(9),  T(10), T(11), T(12),
    T(13), T(14), T(15), T(16), T(17), T(18), T(19), T(20), T(21), T(22), T(23), T(24), T(25),
    T(26), T(27), T(28), T(29), T(30), T(31), T(32), T(33), T(34), T(35), T(36), T(37), T(38),
    T(39), T(40), T(41), T(42), T(43), T(44), T(45), T(46), T(47), T(48), T(49), T(50), T(51),
    T(52), T(53), T(54), T(55), T(56), T(57), T(58), T(59), T(60), T(61), T(62), T(63)};

static bool table_ok(void) {
  for (int i = 0; i < N; i++) {
    if (((volatile const uint32_t *)table)[i] != 0x9E3779B9u * (i + 1)) return false;
  }
  return true;
}

// Called only after the reload; its code is overwritten before the reset.
__attribute__((noinline)) uint32_t restored(void) { return 0x600DC0DE; }

static void fail(const char *why) {
  puts("FAIL reload: ");
  puts(why);
  putchar('\n');
  sim_halt();
  while (1) {
  }
}

int main(void) {
  uint32_t cause = syswdt_cause(SYSWDT_BASE);
  if (cause == SYSWDT_CAUSE_NONE) {
    puts("reload_test: start\n");
    if (!table_ok()) fail("table wrong at start");
    if ((DEV_READ(RELOAD_BASE + RELOAD_STATUS) & 7) != RELOAD_NONE) fail("loader ran at power-on");
    // Damage the image: the table, and the first words of restored()
    // (zero is an illegal instruction).
    for (int i = 0; i < N; i++) ((volatile uint32_t *)table)[i] = 0;
    ((volatile uint32_t *)(uintptr_t)&restored)[0] = 0;
    ((volatile uint32_t *)(uintptr_t)&restored)[1] = 0;
    if (table_ok()) fail("table not damaged");
    puts("reload_test: image damaged, bad kick\n");
    syswdt_start(SYSWDT_BASE, 1000000);
    DEV_WRITE(SYSWDT_BASE + SYSWDT_KICK, 0x1234);
    while (1) {
    }
  }

  syswdt_kick(SYSWDT_BASE);
  uint32_t st = DEV_READ(RELOAD_BASE + RELOAD_STATUS) & 7;
  puts("reload_test: restarted, reload status ");
  puthex(st);
  puts(", words ");
  puthex(DEV_READ(RELOAD_BASE + RELOAD_WORDS));
  putchar('\n');
  if (cause != SYSWDT_CAUSE_BAD_KICK) fail("reset cause");
  if (st != RELOAD_LOADED) fail("image not loaded");
  if (DEV_READ(RELOAD_BASE + RELOAD_LOADS) != 1) fail("LOADS");
  if (errcnt_read(FDIR_BASE, ERRCNT_RELOAD) != 1) fail("error counter of reloads");
  if (!table_ok()) fail("table not restored");
  if (restored() != 0x600DC0DE) fail("code not restored");
  puts("PASS reload\n");
  sim_halt();
  return 0;
}
