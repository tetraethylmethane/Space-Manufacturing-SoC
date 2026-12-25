// Layer-inspection kernels. Every operation mirrors util/inspect_ref.py, so
// the outputs match it bit for bit: change both together.
#include "inspect.h"

#include <stddef.h>

#include "inspect_model.h"

#define PATCH 64
#define GLOBAL_W 80
#define GLOBAL_H 60

// Ping-pong activation buffers (HWC, int8). Every layer reads one and writes
// the other: p holds the larger tensors (up to 32x32x16), q the smaller ones
// and the network input.
static int8_t buf_p[16384] __attribute__((aligned(4)));
static int8_t buf_q[8192] __attribute__((aligned(4)));

static const uint16_t patch_x[5] = {0, 64, 128, 192, 256};
static const uint16_t patch_y[4] = {0, 64, 128, 176};

__attribute__((weak)) void inspect_yield(void) {}

// v / 16 rounded half away from zero.
static inline int32_t rha4(int32_t v) { return v >= 0 ? (v + 8) >> 4 : -((-v + 8) >> 4); }

static inline int8_t norm(int32_t v) {
  int32_t r = rha4(v * INSPECT_GAIN);
  return r > 127 ? 127 : r < -128 ? -128 : (int8_t)r;
}

// acc * m / 2^(31 + sh), rounded half away from zero, clamped to [0, amax].
// A negative product always clamps to 0, so only the positive case rounds.
static inline int8_t requant(int32_t acc, int32_t m, uint32_t sh, int32_t amax) {
  int64_t p = (int64_t)acc * m;
  if (p <= 0) return 0;
  uint32_t n = 31 + sh;
  uint64_t a = ((uint64_t)p + (1ull << (n - 1))) >> n;
  return a > (uint64_t)amax ? (int8_t)amax : (int8_t)a;
}

// Four bytes from an aligned word: a signed weight or an activation, which
// after a ReLU is never negative (every layer but the first reads those).
static inline uint32_t ld4(const int8_t *p) { return *(const uint32_t *)p; }
static inline int32_t sb(uint32_t v, int k) { return (int32_t)(v << (24 - 8 * k)) >> 24; }
static inline int32_t ub(uint32_t v, int k) { return (v >> (8 * k)) & 0xFF; }
static inline int32_t dot4(uint32_t x, uint32_t w) {
  return ub(x, 0) * sb(w, 0) + ub(x, 1) * sb(w, 1) + ub(x, 2) * sb(w, 2) + (int32_t)(x >> 24) * sb(w, 3);
}

// TensorFlow "same" padding for a 3x3 kernel: output size and top/left pad.
static inline int out_size(int n, int s) { return (n + s - 1) / s; }
static inline int pad_before(int n, int s) {
  int total = (out_size(n, s) - 1) * s + 3 - n;
  return total > 0 ? total / 2 : 0;
}

static uint32_t crc32(uint32_t crc, const void *data, size_t n) {
  const uint8_t *p = data;
  while (n--) {
    crc ^= *p++;
    for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1));
  }
  return crc;
}

static uint32_t layer_crc(const inspect_layer_t *L) {
  size_t nw = L->type == INSPECT_CONV ? (size_t)L->cout * 9 * L->cin
              : L->type == INSPECT_DW ? (size_t)L->cout * 9
                                      : (size_t)L->cout * L->cin;
  uint32_t c = crc32(0xFFFFFFFFu, L->w, nw);
  c = crc32(c, L->b, 4u * L->cout);
  c = crc32(c, L->m, 4u * L->cout);
  return crc32(c, L->sh, L->cout);
}

static inline void range_check(const inspect_layer_t *L, int32_t acc, uint32_t flags,
                               inspect_result_t *r) {
  if ((flags & INSPECT_F_RANGE) && (acc < L->lo || acc > L->hi)) r->range_err++;
}

// Full 3x3 convolution (the first layer of each network; one input
// channel). The pixel's nine inputs are gathered once, zero outside the
// image, and reused for every output channel.
static void conv3x3(const inspect_layer_t *L, const int8_t *x, int h, int w, int8_t *y,
                    uint32_t flags, inspect_result_t *r) {
  const int s = L->stride, cout = L->cout;
  const int oh = out_size(h, s), ow = out_size(w, s), pt = pad_before(h, s), pl = pad_before(w, s);
  for (int oy = 0; oy < oh; oy++) {
    for (int ox = 0; ox < ow; ox++) {
      int32_t t[9];
      for (int ky = 0; ky < 3; ky++) {
        int iy = oy * s - pt + ky;
        for (int kx = 0; kx < 3; kx++) {
          int ix = ox * s - pl + kx;
          t[ky * 3 + kx] = (iy < 0 || iy >= h || ix < 0 || ix >= w) ? 0 : x[iy * w + ix];
        }
      }
      for (int o = 0; o < cout; o++) {
        const int8_t *wo = L->w + o * 9;
        int32_t acc = L->b[o] + t[0] * wo[0] + t[1] * wo[1] + t[2] * wo[2] + t[3] * wo[3] +
                      t[4] * wo[4] + t[5] * wo[5] + t[6] * wo[6] + t[7] * wo[7] + t[8] * wo[8];
        range_check(L, acc, flags, r);
        *y++ = requant(acc, L->m[o], L->sh[o], L->amax);
      }
    }
  }
}

// Depthwise 3x3, four channels at a time: their weights are adjacent
// ([3][3][c]) and so are their inputs, so each tap is two word loads.
static void dw3x3(const inspect_layer_t *L, const int8_t *x, int h, int w, int8_t *y,
                  uint32_t flags, inspect_result_t *r) {
  const int s = L->stride, c = L->cout;
  const int oh = out_size(h, s), ow = out_size(w, s), pt = pad_before(h, s), pl = pad_before(w, s);
  for (int oy = 0; oy < oh; oy++) {
    const int iy0 = oy * s - pt;
    const int ky0 = iy0 < 0 ? -iy0 : 0, ky1 = iy0 + 3 > h ? h - iy0 : 3;
    for (int ox = 0; ox < ow; ox++, y += c) {
      const int ix0 = ox * s - pl;
      const int kx0 = ix0 < 0 ? -ix0 : 0, kx1 = ix0 + 3 > w ? w - ix0 : 3;
      for (int k = 0; k < c; k += 4) {
        int32_t a0 = L->b[k], a1 = L->b[k + 1], a2 = L->b[k + 2], a3 = L->b[k + 3];
        for (int ky = ky0; ky < ky1; ky++) {
          const int8_t *xr = x + ((iy0 + ky) * w + ix0) * c + k, *wr = L->w + ky * 3 * c + k;
          for (int kx = kx0; kx < kx1; kx++) {
            uint32_t xv = ld4(xr + kx * c), wv = ld4(wr + kx * c);
            a0 += ub(xv, 0) * sb(wv, 0);
            a1 += ub(xv, 1) * sb(wv, 1);
            a2 += ub(xv, 2) * sb(wv, 2);
            a3 += (int32_t)(xv >> 24) * sb(wv, 3);
          }
        }
        range_check(L, a0, flags, r);
        range_check(L, a1, flags, r);
        range_check(L, a2, flags, r);
        range_check(L, a3, flags, r);
        y[k] = requant(a0, L->m[k], L->sh[k], L->amax);
        y[k + 1] = requant(a1, L->m[k + 1], L->sh[k + 1], L->amax);
        y[k + 2] = requant(a2, L->m[k + 2], L->sh[k + 2], L->amax);
        y[k + 3] = requant(a3, L->m[k + 3], L->sh[k + 3], L->amax);
      }
    }
  }
}

// Pointwise (1x1), four output channels at a time, four inputs per word
// load, with the output-sum checksum (Hari et al.): the sum of a pixel's
// accumulators must equal its inputs times the weights' column sums plus the
// sum of the biases.
static void pw1x1(const inspect_layer_t *L, const int8_t *x, int pixels, int8_t *y,
                  uint32_t flags, inspect_result_t *r) {
  const int cin = L->cin, cout = L->cout;
  int32_t bsum = 0;
  if (flags & INSPECT_F_CSUM)
    for (int o = 0; o < cout; o++) bsum += L->b[o];
  for (int p = 0; p < pixels; p++, x += cin, y += cout) {
    int32_t sum = 0;
    for (int o = 0; o < cout; o += 4) {
      const int8_t *w0 = L->w + o * cin;
      int32_t a0 = L->b[o], a1 = L->b[o + 1], a2 = L->b[o + 2], a3 = L->b[o + 3];
      for (int ci = 0; ci < cin; ci += 4) {
        uint32_t xv = ld4(x + ci);
        a0 += dot4(xv, ld4(w0 + ci));
        a1 += dot4(xv, ld4(w0 + cin + ci));
        a2 += dot4(xv, ld4(w0 + 2 * cin + ci));
        a3 += dot4(xv, ld4(w0 + 3 * cin + ci));
      }
      range_check(L, a0, flags, r);
      range_check(L, a1, flags, r);
      range_check(L, a2, flags, r);
      range_check(L, a3, flags, r);
      sum += a0 + a1 + a2 + a3;
      y[o] = requant(a0, L->m[o], L->sh[o], L->amax);
      y[o + 1] = requant(a1, L->m[o + 1], L->sh[o + 1], L->amax);
      y[o + 2] = requant(a2, L->m[o + 2], L->sh[o + 2], L->amax);
      y[o + 3] = requant(a3, L->m[o + 3], L->sh[o + 3], L->amax);
    }
    if (flags & INSPECT_F_CSUM) {
      int32_t exp = bsum;
      for (int ci = 0; ci < cin; ci++) exp += x[ci] * L->cs[ci];
      if (exp != sum) r->csum_err++;
    }
  }
}

// Runs the layers on the input in buf_q, then global average pooling and the
// fully connected layer into `logits`.
static void run_net(const inspect_layer_t *layers, int nl, int h, int w, const int8_t *fc_w,
                    const int32_t *fc_b, int classes, int32_t *logits, uint32_t flags,
                    inspect_result_t *r) {
  int8_t *in = buf_q, *out = buf_p;
  for (int i = 0; i < nl; i++) {
    const inspect_layer_t *L = &layers[i];
    if (L->type == INSPECT_CONV)
      conv3x3(L, in, h, w, out, flags, r);
    else if (L->type == INSPECT_DW)
      dw3x3(L, in, h, w, out, flags, r);
    else
      pw1x1(L, in, h * w, out, flags, r);
    h = out_size(h, L->stride);
    w = out_size(w, L->stride);
    int8_t *t = in;
    in = out;
    out = t;
    inspect_yield();
  }
  const int c = layers[nl - 1].cout, hw = h * w;
  int32_t gap[64];
  for (int k = 0; k < c; k++) gap[k] = 0;
  for (int p = 0; p < hw; p++)
    for (int k = 0; k < c; k++) gap[k] += in[p * c + k];
  for (int k = 0; k < c; k++) gap[k] = (gap[k] + hw / 2) / hw;
  for (int j = 0; j < classes; j++) {
    int32_t acc = fc_b[j];
    for (int k = 0; k < c; k++) acc += fc_w[j * c + k] * gap[k];
    logits[j] = acc;
  }
}

static void check_crc(const inspect_layer_t *layers, int nl, inspect_result_t *r) {
  for (int i = 0; i < nl; i++)
    if (layer_crc(&layers[i]) != layers[i].crc) r->crc_err++;
}

// Index of the largest logit (the first if tied) and its margin over the next.
static int top2(const int32_t *l, int n, int32_t *margin) {
  int top = 0;
  for (int k = 1; k < n; k++)
    if (l[k] > l[top]) top = k;
  int32_t second = INT32_MIN;
  for (int k = 0; k < n; k++)
    if (k != top && l[k] > second) second = l[k];
  *margin = l[top] - second;
  return top;
}

uint32_t inspect_select(uint32_t covered, uint32_t keep, uint32_t layer, int max) {
  covered &= (1u << INSPECT_PATCHES) - 1;
  uint32_t mask = 0;
  int n = 0;
  for (int i = 0; i < INSPECT_PATCHES && n < max; i++)
    if (keep & covered & (1u << i)) mask |= 1u << i, n++;
  uint32_t rest = covered & ~mask;
  int nrest = 0;
  for (int i = 0; i < INSPECT_PATCHES; i++) nrest += (rest >> i) & 1;
  if (!nrest || n >= max) return mask;
  // Start at position (layer * free slots) in the list of the remaining
  // patches, and wrap around.
  int take = max - n < nrest ? max - n : nrest;
  int start = (int)((layer * (uint32_t)(max - n)) % (uint32_t)nrest);
  for (int pass = 0; pass < 2 && take; pass++)
    for (int i = 0, k = 0; i < INSPECT_PATCHES && take; i++) {
      if (!(rest & (1u << i))) continue;
      int pos = k++;
      if ((pass == 0 && pos >= start) || (pass == 1 && pos < start)) mask |= 1u << i, take--;
    }
  return mask;
}

int inspect_run(const uint8_t *win, int stride, uint32_t mask, uint32_t flags,
                inspect_result_t *r) {
  uint32_t sum = 0;
  for (int y = 0; y < INSPECT_WIN_H; y++)
    for (int x = 0; x < INSPECT_WIN_W; x++) sum += win[y * stride + x];
  const int32_t n = INSPECT_WIN_W * INSPECT_WIN_H, mean = (int32_t)((sum + n / 2) / n);
  r->mean = mean;
  r->crc_err = r->range_err = r->csum_err = 0;
  for (int k = 0; k < INSPECT_PATCH_CLASSES; k++) r->votes[k] = 0;
  int32_t vmargin[INSPECT_PATCH_CLASSES] = {0};

  if (flags & INSPECT_F_CRC) check_crc(pn_layers, PN_LAYERS, r);
  for (int i = 0; i < INSPECT_PATCHES; i++) {
    for (int k = 0; k < INSPECT_PATCH_CLASSES; k++) r->patch[i][k] = 0;
    if (!(mask >> i & 1)) continue;
    const uint8_t *src = win + patch_y[i / 5] * stride + patch_x[i % 5];
    for (int y = 0; y < PATCH; y++)
      for (int x = 0; x < PATCH; x++) buf_q[y * PATCH + x] = norm(src[y * stride + x] - mean);
    run_net(pn_layers, PN_LAYERS, PATCH, PATCH, pn_fc_w, pn_fc_b, INSPECT_PATCH_CLASSES,
            r->patch[i], flags, r);
    int32_t mg;
    int top = top2(r->patch[i], INSPECT_PATCH_CLASSES, &mg);
    if (top != 0 && mg >= inspect_thr_patch[top]) {
      r->votes[top]++;
      if (mg > vmargin[top]) vmargin[top] = mg;
    }
  }

  if (flags & INSPECT_F_CRC) check_crc(gn_layers, GN_LAYERS, r);
  for (int gy = 0; gy < GLOBAL_H; gy++) {
    for (int gx = 0; gx < GLOBAL_W; gx++) {
      const uint8_t *src = win + gy * 4 * stride + gx * 4;
      int32_t s = 0;
      for (int y = 0; y < 4; y++)
        for (int x = 0; x < 4; x++) s += src[y * stride + x];
      buf_q[gy * GLOBAL_W + gx] = norm(((s + 8) >> 4) - mean);
    }
  }
  run_net(gn_layers, GN_LAYERS, GLOBAL_H, GLOBAL_W, gn_fc_w, gn_fc_b, INSPECT_GLOBAL_CLASSES,
          r->global, flags, r);

  int32_t gmg;
  int gtop = top2(r->global, INSPECT_GLOBAL_CLASSES, &gmg);
  if (gtop == 2 && gmg >= inspect_thr_global[2]) {
    r->verdict = INSPECT_SHIFT;
    r->margin = gmg;
  } else if (gtop == 1 && gmg >= inspect_thr_global[1]) {
    r->verdict = INSPECT_WARPING;
    r->margin = gmg;
  } else if (r->votes[3] >= 2) {
    r->verdict = INSPECT_UNDER;
    r->margin = vmargin[3];
  } else if (r->votes[2] >= 2) {
    r->verdict = INSPECT_OVER;
    r->margin = vmargin[2];
  } else if (r->votes[1] >= 2) {
    r->verdict = INSPECT_STRINGING;
    r->margin = vmargin[1];
  } else {
    r->verdict = INSPECT_GOOD;
    r->margin = 0;
  }
  return r->verdict;
}
