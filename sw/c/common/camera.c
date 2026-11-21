#include "camera.h"

#include "dev_access.h"
#include "i2c.h"

uint32_t cam_capture(uint32_t base, uint32_t width, uint32_t height) {
  DEV_WRITE(base + CAM_WIDTH, width);
  DEV_WRITE(base + CAM_HEIGHT, height);
  DEV_WRITE(base + CAM_CTRL, CAM_CTRL_CAPTURE);
  uint32_t st;
  do {
    st = DEV_READ(base + CAM_STATUS);
  } while (st & CAM_STATUS_BUSY);
  return st;
}

int ov7670_write(uint32_t i2c_base, uint8_t reg, uint8_t val) {
  const uint8_t b[2] = {reg, val};
  return i2c_write(i2c_base, OV7670_ADDR, b, 2);
}

// SCCB reads are a write of the register address, a STOP, then a read: the
// OV7670 does not take a repeated START.
int ov7670_read(uint32_t i2c_base, uint8_t reg, uint8_t *val) {
  int err = i2c_write(i2c_base, OV7670_ADDR, &reg, 1);
  if (err) return err;
  return i2c_read(i2c_base, OV7670_ADDR, val, 1);
}

static void delay(uint32_t n) {
  for (volatile uint32_t i = 0; i < n; i++) {
  }
}

// QVGA YUV422 (YUYV), after the Linux ov7670 driver's QVGA window and
// scaling. CLKRC divides XCLK by 2 and COM14 divides PCLK by 2 again for
// the scaler, so PCLK is about 3 MHz from a 12.5 MHz XCLK.
static const uint8_t qvga_yuv[][2] = {
    {0x11, 0x01},  // CLKRC: internal clock = XCLK / 2
    {0x12, 0x10},  // COM7: QVGA, YUV
    {0x0C, 0x04},  // COM3: enable downsampling and scaling
    {0x3E, 0x19},  // COM14: manual scaling, PCLK divide by 2
    {0x70, 0x3A},  // SCALING_XSC
    {0x71, 0x35},  // SCALING_YSC
    {0x72, 0x11},  // SCALING_DCWCTR: downsample by 2 both ways
    {0x73, 0xF1},  // SCALING_PCLK_DIV: divide by 2
    {0xA2, 0x02},  // SCALING_PCLK_DELAY
    {0x17, 0x14},  // HSTART
    {0x18, 0x02},  // HSTOP
    {0x32, 0xA4},  // HREF: low bits of HSTART/HSTOP
    {0x19, 0x03},  // VSTART
    {0x1A, 0x7B},  // VSTOP
    {0x03, 0x0A},  // VREF: low bits of VSTART/VSTOP
    {0x15, 0x00},  // COM10: VSYNC high at frame start, PCLK always on
    {0x3A, 0x04},  // TSLB: YUYV order
    {0x3D, 0xC0},  // COM13: gamma on, UV saturation auto
    {0x40, 0xC0},  // COM15: full output range
    {0x14, 0x18},  // COM9: AGC ceiling 4x
    {0x13, 0xE7},  // COM8: AGC, AWB, AEC on
};

int ov7670_init_qvga(uint32_t i2c_base) {
  uint8_t pid;
  if (ov7670_read(i2c_base, 0x0A, &pid) != 0) return -1;
  if (pid != 0x76) return -2;
  int err = ov7670_write(i2c_base, 0x12, 0x80);  // COM7: reset all registers
  if (err) return err;
  delay(200000);  // the datasheet asks for 1 ms; this is several
  for (uint32_t i = 0; i < sizeof(qvga_yuv) / sizeof(qvga_yuv[0]); i++) {
    err = ov7670_write(i2c_base, qvga_yuv[i][0], qvga_yuv[i][1]);
    if (err) return err;
  }
  return 0;
}
