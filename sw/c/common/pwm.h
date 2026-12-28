// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef PWM_H__
#define PWM_H__

#include <stdint.h>

typedef uint32_t* pwm_t;

#define PWM_FROM_ADDR_AND_INDEX(addr, index) (&(((pwm_t)addr)[2 * index]))

// counter and pulse_width are 8 bits (higher bits are dropped). The output is
// high while pulse_width > the channel's count, so it is always on only with
// counter <= 254 and pulse_width = counter + 1: with counter 255, a
// pulse_width of 256 wraps to 0 and the output stays off.
void set_pwm(pwm_t pwm, uint32_t counter, uint32_t pulse_width);

// Prescaler of channel `index` at PWM base `addr`: the channel's counter
// advances once every prescale + 1 clocks. PWM frequency is
// clock / ((prescale + 1) * (counter + 1)); prescale 19530 with counter 255
// gives 10 Hz, slow enough for a solid-state relay.
#define PWM_PRESCALE_OFFSET 0x400
void set_pwm_prescale(uint32_t addr, uint32_t index, uint16_t prescale);

#endif
