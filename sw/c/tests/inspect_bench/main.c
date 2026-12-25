// Run time of the layer-inspection networks on the core (simulation).
//
// Builds the synthetic test frame of util/inspect_ref.py in the instruction
// RAM (the frame buffer is read-only to the core), runs the networks and
// checks every logit it computes against inspect_golden.h. Then prints
// the cycles and retired instructions of:
//   global       the global network alone (no patches)
//   patch        one patch (one patch plus the global network, minus global)
//   patch+hooks  the same with all three fault-tolerance hooks on (the
//                weight CRC of both networks counts here)
//   full window  20 patches and the global network, from the above
// and ends with "INSPECT: PASS" or "INSPECT: FAIL", then halts the simulator.
#include <stdint.h>

#include "demo_system.h"
#include "inspect.h"
#include "inspect_golden.h"

#define PATCH_MACS 670976u
#define GLOBAL_MACS 245792u

static uint8_t frame[INSPECT_WIN_W * INSPECT_WIN_H] __attribute__((section(".iram_bss")));
static inspect_result_t res;
static int fails;

static inline uint32_t minstret(void) {
  uint32_t v;
  __asm__ volatile("csrr %0, minstret" : "=r"(v));
  return v;
}

static void putdec(uint32_t v) {
  char b[11];
  int n = 0;
  do {
    b[n++] = '0' + v % 10;
    v /= 10;
  } while (v);
  while (n) putchar(b[--n]);
}

// cycles per MAC to two decimals
static void put_cpm(uint32_t cycles, uint32_t macs) {
  uint32_t h = (uint32_t)(((uint64_t)cycles * 100 + macs / 2) / macs);
  putdec(h / 100);
  putchar('.');
  putchar('0' + h / 10 % 10);
  putchar('0' + h % 10);
}

static void make_frame(void) {
  uint32_t s = 0x12345678u;
  for (int y = 0; y < INSPECT_WIN_H; y++) {
    int d = (2 * y) % 97;  // (x + 2y) mod 97, kept as a counter: division is slow
    for (int x = 0; x < INSPECT_WIN_W; x++, d = d == 96 ? 0 : d + 1) {
      s ^= s << 13;
      s ^= s >> 17;
      s ^= s << 5;
      int v = 96 + (((x >> 2) + (y >> 3)) & 1) * 24 + (int)(s & 31) - 16;
      if (d == 0) v = 200;
      if (x >= 60 && x < 120 && y >= 100 && y < 180) v += 40;
      frame[y * INSPECT_WIN_W + x] = v < 0 ? 0 : v > 255 ? 255 : v;
    }
  }
}

static void check(const char *what, int ok) {
  if (!ok) {
    puts("INSPECT: mismatch ");
    puts(what);
    putchar('\n');
    fails++;
  }
}

static void check_full(uint32_t mask) {
  check("mean", res.mean == GOLDEN_MEAN);
  for (int i = 0; i < INSPECT_PATCHES; i++)
    if (mask >> i & 1)
      for (int k = 0; k < INSPECT_PATCH_CLASSES; k++)
        check("patch", res.patch[i][k] == golden_patch[i * INSPECT_PATCH_CLASSES + k]);
  for (int k = 0; k < INSPECT_GLOBAL_CLASSES; k++) check("global", res.global[k] == golden_global[k]);
}

static uint32_t run(uint32_t mask, uint32_t flags, uint32_t *instr) {
  uint32_t i0 = minstret(), c0 = get_mcycle();
  inspect_run(frame, INSPECT_WIN_W, mask, flags, &res);
  uint32_t c1 = get_mcycle(), i1 = minstret();
  *instr = i1 - i0;
  return c1 - c0;
}

static void line(const char *name, uint32_t cycles, uint32_t instr, uint32_t macs) {
  puts("INSPECT: ");
  puts(name);
  puts(" cycles ");
  putdec(cycles);
  puts(" instr ");
  putdec(instr);
  if (macs) {
    puts(" MACs ");
    putdec(macs);
    puts(" cycles/MAC ");
    put_cpm(cycles, macs);
  }
  putchar('\n');
}

int main(void) {
  make_frame();
  uint32_t ig, ip, ih;
  uint32_t g = run(0, 0, &ig);
  check_full(0);
  uint32_t p1 = run(1, 0, &ip);
  check_full(1);
  uint32_t hooks = run(1, INSPECT_F_CRC | INSPECT_F_RANGE | INSPECT_F_CSUM, &ih);
  check_full(1);
  check("hooks", res.crc_err == 0 && res.range_err == 0 && res.csum_err == 0);

  // A full window is 20 patches and the global network; the per-patch
  // cycles do not depend on the patch, so it is computed, not run.
  uint32_t patch = p1 - g, patch_hooks = hooks - g;
  line("global", g, ig, GLOBAL_MACS);
  line("patch", patch, ip - ig, PATCH_MACS);
  line("patch+hooks", patch_hooks, ih - ig, PATCH_MACS);
  line("full window", 20 * patch + g, 20 * (ip - ig) + ig, 20 * PATCH_MACS + GLOBAL_MACS);
  puts(fails ? "INSPECT: FAIL\n" : "INSPECT: PASS\n");
  sim_halt();
  while (1) {
  }
}
