#include "telemetry.h"

#include "demo_system.h"
#include "dev_access.h"
#include "protect.h"

uint64_t cycles64(void) {
  uint32_t hi, lo, hi2;
  do {
    asm volatile("csrr %0, mcycleh" : "=r"(hi));
    asm volatile("csrr %0, mcycle" : "=r"(lo));
    asm volatile("csrr %0, mcycleh" : "=r"(hi2));
  } while (hi != hi2);
  return ((uint64_t)hi << 32) | lo;
}

uint32_t time_ms(void) { return (uint32_t)(cycles64() / (SYSCLK_FREQ / 1000)); }

void out_int(int32_t v) {
  char buf[12];
  int n = 0;
  uint32_t u = v < 0 ? 0u - (uint32_t)v : (uint32_t)v;
  if (v < 0) putchar('-');
  do {
    buf[n++] = (char)('0' + u % 10);
    u /= 10;
  } while (u);
  while (n) putchar(buf[--n]);
}

static void out_fixed(int32_t v, int32_t scale, int places) {
  if (v < 0) {
    putchar('-');
    v = -v;
  }
  out_int(v / scale);
  putchar('.');
  int32_t f = v % scale;
  for (int32_t d = scale / 10; places--; d /= 10) {
    putchar((char)('0' + f / d));
    f %= d;
  }
}

void out_tenths(int32_t v) { out_fixed(v, 10, 1); }
void out_milli(int32_t v) { out_fixed(v, 1000, 3); }

void tel_begin(char tag) {
  putchar(tag);
  putchar(',');
  out_int((int32_t)time_ms());
}

void tel_int(int32_t v) {
  putchar(',');
  out_int(v);
}

void tel_tenths(int32_t v) {
  putchar(',');
  out_tenths(v);
}

void tel_milli(int32_t v) {
  putchar(',');
  out_milli(v);
}

void tel_str(const char *s) {
  putchar(',');
  puts(s);
}

void tel_end(void) { putchar('\n'); }

void tel_errors(void) {
  tel_begin('E');
  for (int n = 0; n < ERRCNT_EVENTS; n++) tel_int((int32_t)errcnt_read(FDIR_BASE, n));
  tel_int((int32_t)DEV_READ(SYSWDT_BASE + SYSWDT_RESETS));
  tel_int((int32_t)syswdt_cause(SYSWDT_BASE));
  tel_end();
}
