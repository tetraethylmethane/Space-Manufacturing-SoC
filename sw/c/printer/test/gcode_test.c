// Host test of the G-code parser. Build and run on the host, from the repo:
//   gcc -Wall -Werror -I sw/c/printer sw/c/printer/gcode.c sw/c/printer/test/gcode_test.c
//   ./a.out
#include <stdio.h>
#include <string.h>

#include "gcode.h"

static int failures;

static void expect(const char *line, int kind, int code, unsigned have, int x, int y, int z, int e,
                   int f, int s) {
  gcode_t g;
  gcode_parse(line, &g);
  int ok = g.kind == kind && (kind == GC_ERROR || kind == GC_EMPTY || kind == GC_END || g.code == code) &&
           ((kind != GC_G && kind != GC_M) ||
            (g.have == have && g.x == x && g.y == y && g.z == z && g.e == e && g.f == f && g.s == s));
  if (!ok) {
    printf("FAIL \"%s\": kind %d code %d have %x x %d y %d z %d e %d f %d s %d (%s)\n", line, g.kind,
           g.code, g.have, g.x, g.y, g.z, g.e, g.f, g.s, g.error ? g.error : "");
    failures++;
  }
}

int main(void) {
  expect("", GC_EMPTY, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("   ", GC_EMPTY, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("; a comment", GC_EMPTY, 0, 0, 0, 0, 0, 0, 0, 0);
  expect(";LAYER:0", GC_LAYER, 0, 0, 0, 0, 0, 0, 0, 0);
  expect(";LAYER:123", GC_LAYER, 123, 0, 0, 0, 0, 0, 0, 0);
  expect(";LAYER:END", GC_END, 0, 0, 0, 0, 0, 0, 0, 0);
  expect(";END gcode", GC_END, 0, 0, 0, 0, 0, 0, 0, 0);
  expect(";LAYER:", GC_EMPTY, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G28", GC_G, 28, 0, 0, 0, 0, 0, 0, 0);
  expect("G28 X Y", GC_G, 28, GC_X | GC_Y, 0, 0, 0, 0, 0, 0);
  expect("G1 X10 Y20.5 Z0.2 E1.23456 F1800", GC_G, 1, GC_X | GC_Y | GC_Z | GC_E | GC_F, 10000,
         20500, 200, 1234, 1800000, 0);
  expect("g1 x-1.5 y+2", GC_G, 1, GC_X | GC_Y, -1500, 2000, 0, 0, 0, 0);
  expect("G1X1Y2E.5", GC_G, 1, GC_X | GC_Y | GC_E, 1000, 2000, 0, 500, 0, 0);
  expect("G1 X1 ; move", GC_G, 1, GC_X, 1000, 0, 0, 0, 0, 0);
  expect("G1 X1\r", GC_G, 1, GC_X, 1000, 0, 0, 0, 0, 0);
  expect("M104 S200", GC_M, 104, GC_S, 0, 0, 0, 0, 0, 200000);
  expect("M112", GC_M, 112, 0, 0, 0, 0, 0, 0, 0);
  expect("T0", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("N10 G1 X1*45", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G1 X1 X2", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G1 P5", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G1 X1.2.3", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G1 X-", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G1 X9999999", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);
  expect("G12345", GC_ERROR, 0, 0, 0, 0, 0, 0, 0, 0);

  gcode_t g;
  gcode_parse("G1 X Y5", &g);
  if (g.kind != GC_G || g.bare != GC_X || g.y != 5000) {
    printf("FAIL bare X: kind %d bare %x\n", g.kind, g.bare);
    failures++;
  }

  printf(failures ? "gcode_test: %d FAILED\n" : "gcode_test: PASS\n", failures);
  return failures != 0;
}
