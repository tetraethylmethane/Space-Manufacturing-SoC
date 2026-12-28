#include "gcode.h"

static int is_space(char c) { return c == ' ' || c == '\t' || c == '\r'; }

static int starts_with(const char *s, const char *prefix) {
  while (*prefix) {
    if (*s++ != *prefix++) return 0;
  }
  return 1;
}

// A number with up to three decimals, as thousandths. Returns the character
// after it, or 0 if there is no number or it is out of range.
static const char *parse_milli(const char *p, int32_t *out) {
  int neg = 0;
  if (*p == '-' || *p == '+') neg = *p++ == '-';
  int32_t whole = 0, frac = 0;
  int digits = 0, fdigits = 0;
  while (*p >= '0' && *p <= '9') {
    if (whole > 99999) return 0;  // over 100 m: not a coordinate
    whole = whole * 10 + (*p++ - '0');
    digits++;
  }
  if (*p == '.') {
    p++;
    while (*p >= '0' && *p <= '9') {
      if (fdigits < 3) {
        frac = frac * 10 + (*p - '0');
        fdigits++;
      }
      p++;
      digits++;
    }
  }
  if (!digits) return 0;
  while (fdigits++ < 3) frac *= 10;
  int32_t v = whole * 1000 + frac;
  *out = neg ? -v : v;
  return p;
}

static void comment(const char *p, gcode_t *g) {
  // p points after the ';'.
  if (starts_with(p, "LAYER:")) {
    p += 6;
    if (starts_with(p, "END")) {
      g->kind = GC_END;
      return;
    }
    uint32_t n = 0;
    int digits = 0;
    while (*p >= '0' && *p <= '9' && n < 100000) {
      n = n * 10 + (uint32_t)(*p++ - '0');
      digits++;
    }
    if (digits && n < 65536) {
      g->kind = GC_LAYER;
      g->code = (uint16_t)n;
    }
  } else if (starts_with(p, "END")) {
    g->kind = GC_END;
  }
}

void gcode_parse(const char *line, gcode_t *g) {
  g->kind = GC_EMPTY;
  g->code = 0;
  g->have = 0;
  g->bare = 0;
  g->x = g->y = g->z = g->e = g->f = g->s = 0;
  g->error = 0;

  const char *p = line;
  while (is_space(*p)) p++;
  if (*p == ';') {
    comment(p + 1, g);
    return;
  }
  if (*p == 0) return;

  char c = *p++;
  if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
  if (c != 'G' && c != 'M') {
    g->kind = GC_ERROR;
    g->error = "unsupported";
    return;
  }
  uint32_t n = 0;
  int digits = 0;
  while (*p >= '0' && *p <= '9') {
    n = n * 10 + (uint32_t)(*p++ - '0');
    if (++digits > 4) break;
  }
  if (!digits || digits > 4) {
    g->kind = GC_ERROR;
    g->error = "bad command number";
    return;
  }
  g->kind = c == 'G' ? GC_G : GC_M;
  g->code = (uint16_t)n;

  for (;;) {
    while (is_space(*p)) p++;
    if (*p == 0 || *p == ';') return;
    char w = *p++;
    if (w >= 'a' && w <= 'z') w = (char)(w - 'a' + 'A');
    uint32_t bit;
    int32_t *dst;
    switch (w) {
      case 'X': bit = GC_X; dst = &g->x; break;
      case 'Y': bit = GC_Y; dst = &g->y; break;
      case 'Z': bit = GC_Z; dst = &g->z; break;
      case 'E': bit = GC_E; dst = &g->e; break;
      case 'F': bit = GC_F; dst = &g->f; break;
      case 'S': bit = GC_S; dst = &g->s; break;
      default:
        g->kind = GC_ERROR;
        g->error = "unsupported word";
        return;
    }
    if (g->have & bit) {
      g->kind = GC_ERROR;
      g->error = "word given twice";
      return;
    }
    // G28 X Y and M84 X take letters alone.
    if (*p == 0 || is_space(*p) || *p == ';') {
      g->have |= bit;
      g->bare |= bit;
      continue;
    }
    const char *q = parse_milli(p, dst);
    if (!q) {
      g->kind = GC_ERROR;
      g->error = "bad number";
      return;
    }
    p = q;
    g->have |= bit;
  }
}
