// G-code line parser for the subset in doc/chip-printer-spec.md, section 4.
// Plain C with no hardware access, so it also builds and runs on the host
// (sw/c/printer/test/gcode_test.c).
#ifndef PRINTER_GCODE_H_
#define PRINTER_GCODE_H_

#include <stdint.h>

#define GCODE_LINE_MAX 96

enum {
  GC_EMPTY,    // blank line or a comment with no meaning to the firmware
  GC_G,        // G<num>
  GC_M,        // M<num>
  GC_LAYER,    // ;LAYER:<n> comment: a new layer starts
  GC_END,      // ;END comment: the print's last layer is done
  GC_ERROR     // could not parse; `error` says why
};

// Word letters with a value, as bits of `have`.
#define GC_X (1u << 0)
#define GC_Y (1u << 1)
#define GC_Z (1u << 2)
#define GC_E (1u << 3)
#define GC_F (1u << 4)
#define GC_S (1u << 5)

typedef struct {
  uint8_t kind;   // GC_*
  uint16_t code;  // the number after G or M; the layer for GC_LAYER
  uint32_t have;  // GC_X ... GC_S
  uint32_t bare;  // of those, the letters given with no number (G28 X Y)
  // Values in thousandths (micrometres for X, Y, Z, E; mm/min x 1000 for F;
  // degrees x 1000 for S).
  int32_t x, y, z, e, f, s;
  const char *error;
} gcode_t;

// Parses one line (without its newline). Words are a letter and a number,
// in any order, separated by spaces or not; ';' starts a comment. Numbers
// take up to three decimals; more are cut off.
void gcode_parse(const char *line, gcode_t *g);

#endif  // PRINTER_GCODE_H_
