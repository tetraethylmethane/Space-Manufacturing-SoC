// Fault-injection workload for the inspection networks (RQ2), for
// util/fault_campaign.py (simulation only).
//
// A reduced inference, one patch and the global network, on the synthetic
// test frame, so that a run is a few million cycles. It prints
//   FI: VERDICT <class>
//   FI: RESULT <signature> ALERTS ...
// in the format of fi_workload, where the signature is a CRC of every logit
// and the verdict. The campaign scores a run whose logits changed but whose
// verdict did not as benign, and a changed verdict as silent corruption.
//
// Built twice: fi_inspect with the fault-tolerance hooks off and
// fi_inspect_hooks with all three on. When a hook fires, the program prints
//   FI: DETECT <crc errors> <range errors> <checksum errors>
// and acts as the FDIR would: a weight CRC error resets the SoC, so the
// program and its weights are reloaded from flash; a range or checksum error
// runs the inference again, and resets the SoC if it fires a second time.
// Resets, exceptions and the triplicated core's resync are handled as in
// fi_workload.
#include <stdint.h>

#include "demo_system.h"
#include "dev_access.h"
#include "inspect.h"
#include "protect.h"

#ifdef FI_HOOKS
#define FLAGS (INSPECT_F_CRC | INSPECT_F_RANGE | INSPECT_F_CSUM)
#else
#define FLAGS 0
#endif
#define MASK (1u << 7)  // one patch, in the middle of the window
#define WDT_TIMEOUT 4000000          // clocks; the longest layer is ~1.6 M

static uint8_t frame[INSPECT_WIN_W * INSPECT_WIN_H] __attribute__((section(".iram_bss")));
static inspect_result_t res;

void inspect_yield(void) { syswdt_kick(SYSWDT_BASE); }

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

static uint32_t crc32(uint32_t crc, const void *data, int n) {
  const uint8_t *p = data;
  while (n--) {
    crc ^= *p++;
    for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1));
  }
  return crc;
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

// Runs the inference; returns nonzero if a hook fired.
static int infer(void) {
  inspect_run(frame, INSPECT_WIN_W, MASK, FLAGS, &res);
  if (!(res.crc_err | res.range_err | res.csum_err)) return 0;
  puts("FI: DETECT ");
  puthex(res.crc_err);
  putchar(' ');
  puthex(res.range_err);
  putchar(' ');
  puthex(res.csum_err);
  putchar('\n');
  return 1;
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

  make_frame();
  syswdt_kick(SYSWDT_BASE);
  if (infer()) {
    if (res.crc_err || infer()) syswdt_reset(SYSWDT_BASE);  // reload from flash
  }

  if (syswdt_resync_pending(SYSWDT_BASE)) {
    puts("FI: RESYNC\n");
    syswdt_reset(SYSWDT_BASE);
  }

  uint32_t sig = 0xFFFFFFFFu;
  for (int i = 0; i < INSPECT_PATCHES; i++)
    if (MASK >> i & 1) sig = crc32(sig, res.patch[i], sizeof res.patch[i]);
  sig = crc32(sig, res.global, sizeof res.global);
  sig = crc32(sig, &res.verdict, 1);
  puts("FI: VERDICT ");
  puthex(res.verdict);
  putchar('\n');
  puts("FI: RESULT ");
  puthex(sig);
  report();
  return 0;
}
