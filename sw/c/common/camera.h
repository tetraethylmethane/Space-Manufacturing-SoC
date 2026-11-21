#ifndef CAMERA_H__
#define CAMERA_H__

#include <stdint.h>

// OV7670 camera capture (rtl/system/cam_capture.sv). Pixels land in the
// frame buffer at FBUF_BASE, one byte each, row after row.
#define CAM_CTRL 0x00
#define CAM_STATUS 0x04
#define CAM_WIDTH 0x08
#define CAM_HEIGHT 0x0C
#define CAM_FORMAT 0x10
#define CAM_TIMEOUT 0x14
#define CAM_LINES 0x18
#define CAM_FRAMES 0x1C
#define CAM_XCLK 0x20
#define CAM_LINE_LEN 0x24

#define CAM_CTRL_CAPTURE (1 << 0)
#define CAM_CTRL_ABORT (1 << 1)

#define CAM_STATUS_BUSY (1 << 0)
#define CAM_STATUS_DONE (1 << 1)
#define CAM_STATUS_TIMEOUT (1 << 2)
#define CAM_STATUS_SHORT_FRAME (1 << 3)
#define CAM_STATUS_LINE_ERR (1 << 4)
#define CAM_STATUS_OVERFLOW (1 << 5)
#define CAM_STATUS_ABORTED (1 << 6)
#define CAM_STATUS_ERRORS 0x7C

#define CAM_FB_BYTES 76800u
#define OV7670_ADDR 0x21

// Capture one frame of width x height pixels and wait for it. Returns the
// STATUS register: CAM_STATUS_DONE alone means a clean frame.
uint32_t cam_capture(uint32_t base, uint32_t width, uint32_t height);

// SCCB register access over the I2C controller (already initialised, at
// most 400 kHz). Return 0, or an I2C error code.
int ov7670_write(uint32_t i2c_base, uint8_t reg, uint8_t val);
int ov7670_read(uint32_t i2c_base, uint8_t reg, uint8_t *val);

// Check the product ID, reset the camera and set QVGA (320 x 240) YUV422,
// with PCLK slowed for sampling. XCLK must be running (the reset default).
// Returns 0, -1 if no camera answers, -2 if the ID is wrong, or an I2C
// error from the register writes.
int ov7670_init_qvga(uint32_t i2c_base);

#endif  // CAMERA_H__
