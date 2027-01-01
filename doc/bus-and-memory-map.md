# Bus interface and memory map

Frozen on 30 October 2026 for the month-2 gate. Every block written from now on
targets the bus below and sits at the address given here. The values live in
three places that must agree: this document, `rtl/system/soc_pkg.sv` and
`sw/c/common/demo_system_regs.h`.

To change anything here, write the reason under [Changes](#changes), get it
reviewed, and update all three places in the same commit.

## Bus

There are two hosts and one shared bus. The Ibex data port has priority, and
the debug module comes second. Instruction fetch does not use this bus: it has
its own port into RAM, and into the debug module for debugging. Code can
therefore only run from RAM.

Each device sees five request signals and returns three response signals. They
are defined as `soc_pkg::bus_req_t` and `soc_pkg::bus_rsp_t`.

| Signal | Width | Direction | Meaning |
|---|---|---|---|
| `req` | 1 | to device | Access this cycle |
| `addr` | 32 | to device | Byte address, full width (decode your offset from the low bits) |
| `we` | 1 | to device | 1 = write, 0 = read |
| `be` | 4 | to device | Byte enables for writes |
| `wdata` | 32 | to device | Write data |
| `rvalid` | 1 | from device | Response, exactly one cycle after `req` |
| `rdata` | 32 | from device | Read data, valid with `rvalid` |
| `err` | 1 | from device | Access fault, valid with `rvalid` |

Rules for every device:

1. **Answer in one cycle.** Raise `rvalid` on the cycle after every `req`, for
   reads and writes alike. The bus has no wait states and no `gnt` on the
   device side.
2. **Slow blocks don't stall the bus.** A device that cannot produce data in
   one cycle (QSPI streamer, camera, I²C) buffers it in a FIFO and exposes a
   status register that firmware polls, or raises an interrupt.
3. **Registers are 32-bit and word-aligned.** Writes honour `be`. Reads return
   the whole word.
4. **Use `err` for real faults only:** a write to a read-only register, or an
   offset with no register behind it. The core turns `err` into a load or
   store access fault.
5. **Accesses outside every window fault.** If no device claims an address,
   the bus answers with `err`. Firmware can rely on that.
6. **Each block gets its own testbench.** Drive the block through these eight
   signals in Verilator without the core. Write the testbench before the
   block.

Ibex itself is the only part that knows which core is underneath. If the core
ever changes, an adapter between that core's interface and this bus is the
only new RTL.

## Memory map

Every window is a power of two and aligned to its size. A device is selected by
`(addr & ~(size - 1)) == base`.

| Base | Size | Block | Status |
|---|---|---|---|
| `0x0000_0000` | 128 KiB | Instruction RAM (BRAM); Ibex boots at `0x0000_0080` | Populated: code, read-only data, initial values of `.data` |
| `0x0002_0000` | 128 KiB | Data RAM (BRAM), 48 KiB populated | Populated: `.data`, `.bss`, stack |
| `0x0004_0000` | 128 KiB | Frame buffer (BRAM), 75 KiB used for 320×240 greyscale | Populated |
| `0x1000_0000` | 4 KiB | GPIO: LEDs, switches, buttons | Populated |
| `0x1000_1000` | 4 KiB | UART | Populated |
| `0x1000_2000` | 4 KiB | Timer (`mtime` at +0x0, `mtimecmp` at +0x8) | Populated |
| `0x1000_3000` | 4 KiB | I²C master | Populated |
| `0x1000_4000` | 4 KiB | SPI master | Populated |
| `0x1000_5000` | 4 KiB | PWM (heaters) | Populated |
| `0x1000_6000` | 4 KiB | Step/dir motion | Populated |
| `0x1000_7000` | 4 KiB | XADC interface | Populated |
| `0x1000_8000` | 4 KiB | Camera capture control | Populated |
| `0x1000_9000` | 4 KiB | QSPI weight streamer | Populated |
| `0x1000_F000` | 4 KiB | Simulation control (Verilator only) | Populated |
| `0x1001_0000` | 4 KiB | Error counters / FDIR (WP2) | Populated |
| `0x1001_1000` | 4 KiB | Heater watchdog (WP2) | Populated |
| `0x1001_2000` | 4 KiB | Scrubber control (WP2) | Populated |
| `0x1001_3000` | 4 KiB | SEM IP interface (WP2) | Populated |
| `0x1001_4000` | 4 KiB | Thermal interlock (WP2) | Populated |
| `0x1001_5000` | 4 KiB | System watchdog (WP2) | Populated |
| `0x1001_6000` | 4 KiB | Program reload from flash (WP2) | Populated |
| `0x1001_7000` | 4 KiB | Data RAM scrubber (WP2) | Populated |
| `0x1A11_0000` | 64 KiB | Debug module (JTAG) | Populated |

Everything else is unmapped and faults.

Notes:

- **Code in the IRAM, data in the data RAM.** The linker script
  (`sw/common/link.ld`) puts code, read-only data and the initial values of
  `.data` in the IRAM, and `.data`, `.bss` and an 8 KiB stack (at the top) in
  the 48 KiB data RAM. `crt0` copies `.data` across at every start, a system
  watchdog reset included, so a reload from flash restores it too.
- **Windows are bigger than the memory behind them.** Block RAM gives 300 KB
  usable (75 tiles of 4 KB; see the build guide). The data RAM gets 48 KiB of
  its 128 KiB window: in the hardened builds the RAMs' ECC check bits take
  tiles of their own, and 48 KiB is the most that fits beside them. A load or
  store in the data RAM window beyond 48 KiB gets an error response (an access
  fault) rather than reaching an alias. In the other windows, accesses to the
  unpopulated part are not guaranteed to fault, so firmware must stay inside
  the populated size.
- **The frame buffer window is 128 KiB** because a 75 KiB buffer needs a
  power-of-two window. The 53 KiB left over is not backed by memory.
- **Simulation control** prints characters to the Verilator log (byte write
  to +0x0) and ends the simulation (write 1 to +0x8). On the FPGA it does
  nothing.
- **SPI registers:** TX at +0x0 (a write pushes one byte), status at +0x4
  (bit 0 TX full, bit 1 TX empty, bit 2 RX valid), RX at +0x8 (last byte
  received; reading it clears RX valid), DIV at +0xC (SCK half period in
  clocks; reset 2 = 12.5 MHz, 6 = 4.17 MHz for the MAX6675), CS at +0x10
  (four chip-select pins, active low, reset all high). Mode 0.
- **I²C registers:** prescale at +0x0 (system clocks per quarter SCL period;
  reset 125 = 100 kHz, 31 ≈ 400 kHz), command at +0x4, status at +0x8
  (bit 0 busy, bit 1 NACK, bit 2 timeout), RX at +0xC (last byte read),
  TIMEOUT at +0x10 (clocks SCL may be held low; reset 25 ms; 0 = no limit;
  on timeout the controller releases both lines and goes idle). A command is
  START, then WRITE (bits 7:0) or READ, then STOP, each one optional: bit 8
  START, bit 9 STOP, bit 10 WRITE, bit 11 READ, bit 12 NACK the byte read.
  Commands written while busy are dropped. Clock stretching is supported;
  multi-master arbitration is not.
- **Motion registers:** four axes (X, Y, Z, E), axis *n* at +0x20·*n*:
  INTERVAL +0x0, ADD +0x4 and PUSH +0x8 (bits 15:0 COUNT, bit 31 DIR) queue a
  segment of COUNT steps, the first INTERVAL clocks after the segment starts
  and the interval changing by the signed ADD after each step (COUNT = 0 is a
  dwell). STATUS +0xC (bit 0 active, 1 full, 2 empty, 3 endstop stop, 4 push
  while full; write 1 to clear 3 or 4; bits 12:8 queue level), POSITION +0x10,
  CONFIG +0x14 (invert DIR, stop on endstop, endstop polarity, DIR towards the
  endstop), ENDSTOP +0x18. Global: CTRL +0x100 (bit 0 RUN, write bit 1 to
  abort), ACTIVE +0x104, ENABLE +0x108, MODE +0x10C (bit 0 CoreXY: axes 0 and
  1 are motors A and B, X = A + B and Y = A − B, and the X and Y endstops stop
  both motors). Queues hold 16 segments; segments join
  with no gap; axes queued with RUN clear start on the same clock. STEP is
  high for 2.5 µs, steps are at least 5 µs apart, and DIR changes only while
  STEP is low.
- **XADC registers** (read-only): die temperature at +0x00, VCCINT +0x04,
  VCCAUX +0x08, VCCBRAM +0x0C, VP/VN +0x10, flags +0x14, and at +0x18 a count
  of completed passes, and aux channel *n* at +0x40+4*n* for channels
  enabled at build time (`AuxMask`; 0, 1, 2, 8 and 9 on the Boolean Board). Values are raw
  XADC words with the 12-bit code in bits 15:4. VP/VN is the board's
  potentiometer (0–1.0 V). The block polls the XADC continuously into shadow registers, so
  reads take one cycle like everything else.
- **Heater watchdog registers:** CTRL +0x00 (bit 0 ENABLE; cannot be cleared
  until reset), TIMEOUT +0x04 (clocks; reset 50,000,000 = 1 s; locked once
  enabled), KICK +0x08 (write the key `0x5AFE_C0DE` to restart the count; any
  other value expires it at once), STATUS +0x0C (bit 0 expired, bit 1 armed,
  bit 2 bad kick; write the key to clear and re-arm), COUNT +0x10, EXPIRIES
  +0x14 (saturating 16-bit). The PWM channels marked in `HeaterMask` (12–15 on
  the Boolean Board) are held low unless the watchdog is armed, so a program
  that never enables it cannot switch a heater on.
- **Thermal interlock registers:** CTRL +0x00 (bit 0 ARM; cannot be cleared
  until reset), STATUS +0x04 (bit 0 armed, bit 1 tripped, bits 10:8 trip per
  channel, bits 18:16 stale per channel; write the key to clear the trips of
  channels back inside their window), TRIPS +0x08, ALLOW +0x0C (PWM channels
  it lets through), FILTER +0x10 (samples in a row to trip; reset 3), STALE
  +0x14 (clocks without a sample; reset 5,000,000 = 100 ms), LO and HI per
  channel at +0x20 + 8n and +0x24 + 8n (12-bit codes), LAST per channel at
  +0x60 + 4n. FILTER, STALE, LO and HI are locked once armed. Channel 0 is the
  bed thermistor (VAUX0, guards PWM 13), 1 the chamber thermistor (VAUX8, PWM
  14), 2 the die temperature (every heater channel). A guarded channel is off
  until the interlock is armed, as with the heater watchdog. It reads the
  samples xadc_host already takes, so it adds no bus traffic.
- **System watchdog registers:** CTRL +0x00 (bit 0 ENABLE, cannot be cleared
  until power-on reset; bit 1 RESYNC_OFF, write 1 to stop resync resets),
  TIMEOUT +0x04 (reset 2 s of clocks; locked once enabled), KICK +0x08 (the
  key restarts the count; any other value resets the SoC), CAUSE +0x0C (last
  reset: 0 none, 1 timeout, 2 bad kick, 3 fault, 4 software, 5 resync; write
  the key to clear), COUNT +0x10, RESETS +0x14, RESET +0x18 (write the key to
  reset the SoC at once), RESYNC +0x1C (clocks from a triplicated-core
  outvote to the forced reset; reset 100 ms of clocks; locked once enabled),
  PENDING +0x20 (clocks left before that reset, 0 if none is due), STREAK
  +0x24 (resync resets in a row; after three, resync resets stop until
  power-on, for a core that has failed for good). A reset holds the core and
  every block except this one, the error counters and the debug module for 16
  clocks. An Ibex major alert resets the SoC whether or not it is enabled, and
  so does the resync deadline. It stays enabled through its own resets.
- **Error counters registers:** COUNT *n* at +0x00 + 4*n* for events 0–15
  (0 Ibex minor alert, 1 Ibex major alert, 2 Ibex bus alert, 3 bus error
  response to the core, 4 heater watchdog expiry, 5 thermal interlock trip,
  6 system watchdog reset, 7 instruction RAM ECC correction, 8 instruction
  RAM ECC uncorrectable error, 9 triplicated core outvoted, 10 program
  reloaded, 11 SEM correction, 12 SEM uncorrectable error, 13 data RAM ECC
  correction, 14 data RAM ECC uncorrectable error, 15 peripheral state vote mismatch,
  C2 and C3, and C4's safety blocks), LEVEL +0x40, SEEN +0x44 (events since the last
  clear), CLEAR +0x48 (write the key). Counts saturate at 2³² − 1 and survive
  a system watchdog reset. An input that stays high counts once.
- **Scrubber registers**, the same at `0x1001_2000` (instruction RAM) and
  `0x1001_7000` (data RAM) (hardened builds; in the baseline they read 0 except
  STATUS): CTRL +0x00 (bit 0 scrub, reset on; bit 1 LOCK), INTERVAL +0x04
  (idle clocks between scrub reads, reset 255), ADDR +0x08, PASSES +0x0C,
  FIXED +0x10 (words corrected and written back), CORRECTED +0x14 (single-bit
  errors corrected on reads and fetches), UNCORR +0x18, LAST +0x1C (bit 31
  valid, bit 30 uncorrectable, word index), STATUS +0x20 (bit 0 power-on pass
  done), and a test hook: INJ_ADDR +0x24, INJ_DATA +0x28, INJ_CHECK +0x2C,
  INJECT +0x30 (write the key to flip those stored bits). The RAM stores 7
  check bits per word; a double-bit error is an error response, so the core
  takes an access fault. The scrubber leaves at least one clock between two of
  its reads, so a word whose write-back the bus blocked is read again.
- **SEM registers:** STATUS +0x00 (the controller's eight status pins),
  CORRECTIONS +0x04, UNCORR +0x08, HEARTBEATS +0x0C, INJ_LO +0x10, INJ_HI
  +0x14, INJECT +0x18 (write the key to send INJ_HI:INJ_LO as a command; reads
  the number sent), MON_TX +0x1C (a byte to the controller's monitor input;
  reads bit 0 full, bit 1 empty), MON_RX +0x20 (pops a byte from the
  controller, bit 8 valid).
- **Program reload registers:** CTRL +0x00 (bit 0 enable, reset on; bit 1
  LOCK), FLASH_ADDR +0x04 (reset `0x0038_0000`), STATUS +0x08 (bits 2:0 last
  attempt: 1 loaded, 2 no image, 3 too large, 4 CRC mismatch; bit 8 busy),
  LOADS +0x0C, WORDS +0x10, CRC +0x14. After each system watchdog reset it
  keeps the core in reset, loads the image from flash and checks its CRC; the
  image format is in `rtl/system/img_loader.sv`.
- **QSPI streamer registers:** CTRL +0x00 (write bit 0 START, bit 1 ABORT;
  read bit 0 BUSY), CMD +0x04 (opcode in bits 7:0, bit 8 send a 24-bit
  address, bit 9 quad data, dummy clocks in 15:12, bytes from TXDATA in
  18:16; reset `0x810B`, fast read), ADDR +0x08, LEN +0x0C (bytes to read, 0
  for a command alone), DIV +0x10 (SCK = clock / (2(DIV+1)); reset 1,
  12.5 MHz), TXDATA +0x14, STATUS +0x18 (busy, done, underflow, aborted, FIFO
  level in 12:8), DATA +0x1C (pops one word; first byte in bits 7:0), REMAIN
  +0x20. The FIFO holds 16 words; while it is full SCK stops, so no data is
  lost. Quad read is CMD `0x836B`, and needs the flash's CR1 QUAD bit.
- **Camera registers:** CTRL +0x00 (write bit 0 CAPTURE, bit 1 ABORT; read
  bit 0 BUSY), STATUS +0x04 (busy, done, timeout, short frame, line error,
  overflow, aborted), WIDTH +0x08 (reset 320, a multiple of 4), HEIGHT +0x0C
  (reset 240), FORMAT +0x10 (bit 0: Y in the second byte of each pair),
  TIMEOUT +0x14 (clocks; reset 2 s), LINES +0x18, FRAMES +0x1C, XCLK +0x20
  (bit 0, reset on), LINE_LEN +0x24. A capture stores one frame's Y bytes in
  the frame buffer, pixel *n* at byte *n*. The frame buffer is read-only from
  the bus: writes, and reads past 76,800 bytes, return `err`.
- **PWM registers:** channel *n* has its pulse width at +8*n*, its period
  (counter maximum) at +8*n*+4, low 8 bits used, and a 16-bit prescaler at
  +0x400+4*n* (the counter advances every prescale+1 clocks; reset 0). PWM
  frequency is clock / ((prescale+1)(max+1)), down to about 3 Hz for heaters
  on relays. Write-only; reads return 0.
- **The compliance build is the one exception.** The `sim_riscof` target moves
  RAM to `0x0040_0000` with 4 MiB, because some `riscv-arch-test` tests are
  larger than 128 KiB. That address is unmapped in the real map, so the two
  never meet.

## Changes

| Date | Change | Reason |
|---|---|---|
| 30 Oct 2026 | Frozen. Moved from the upstream demo-system layout (RAM at `0x0010_0000`, peripherals at `0x8000_xxxx`) to this map. Frame buffer window widened from 64 KiB to 128 KiB. Simulation control moved to `0x1000_F000`; debug module kept at `0x1A11_0000`. | Month-2 gate. The 64 KiB window could not hold the 75 KiB frame buffer. The old simulation-control address would have landed inside the data RAM. |
| 30 Oct 2026 | Data RAM to be populated with 64 KiB, not 128 KiB. Addresses unchanged. | Block RAM holds 300 KB of data, not 337 KB (the larger figure counts parity bits). 128 + 128 + 75 KB did not fit. |
| 31 Oct 2026 | SPI gains an RX register at +0x8 and an RX-valid status bit. Addresses unchanged. | Firmware could only send; the loopback test needs to read back. |
| 20 Nov 2026 | SPI gains DIV (+0xC) and CS (+0x10); PWM gains prescalers at +0x400; I²C gains TIMEOUT (+0x10) and a timeout status bit; XADC gains optional aux channels at +0x40. Addresses unchanged. | Mismatches found while drafting the chip-to-printer spec: the thermocouples need a slower SPI and chip selects, heaters on relays need slow PWM, and a stuck I²C bus hung the controller. |
| 13 Nov 2026 | Step/dir motion populated at its reserved address. | The printer's four axes. |
| 20 Nov 2026 | Heater watchdog populated at its reserved address. | A crash or a hang must not leave a heater on. |
| 21 Nov 2026 | QSPI weight streamer, camera capture and frame buffer populated at their reserved addresses. | Model weights from flash and the layer image. |
| 21 Nov 2026 | Error counters populated at their reserved address. Thermal interlock added at `0x1001_4000` and system watchdog at `0x1001_5000`, in unused space after the WP2 block; nothing moves. | Hardware protection that does not depend on firmware, and the event counts the fault-injection campaign reads. |
| 22 Nov 2026 | System watchdog gains RESET (+0x18), RESYNC (+0x1C), PENDING (+0x20), STREAK (+0x24), CTRL bit 1 and CAUSE values 4 and 5. | Firmware resets on an unexpected exception; the triplicated core is brought back into step after an outvote. |
| 21 Nov 2026 | Scrubber and SEM interface populated at their reserved addresses; program reload added at `0x1001_6000`. The bus may hold a host's grant for one clock after a partial store to the ECC RAM, and while the RAM's power-on pass or a reload runs; `rvalid` timing is unchanged. | Memory ECC (stores of less than a word are read-modify-write), configuration-memory scrubbing, and recovery from a corrupted RAM image. |
| 23 Dec 2026 | Data RAM populated with 48 KiB, not 64 KiB; addresses unchanged. Its scrubber added at `0x1001_7000`, in unused space after the WP2 block. An access beyond 48 KiB in the data RAM window gets an error response. Error counters gain events 13 and 14 (data RAM ECC). `.data`, `.bss` and the stack move to the data RAM. | With ECC the RAMs' check bits take 7 tiles for the IRAM and 3 for a 48 KiB data RAM; a 64 KiB data RAM (16 + 3.5 tiles) would bring the hardened builds to 79 of 75 tiles. |
| 1 Nov 2026 | XADC interface populated at its reserved address. | On-chip temperature and supply readings, needed for the power and thermal measurements. |
| 1 Nov 2026 | I²C master populated at its reserved address. SPI instance set to mode 0 (it was built as mode 1). | First sensor bus. The SPI block test and its timing fix cover mode 0, but the system used mode 1. |
| 30 Dec 2026 | Error counters gain event 15 (peripheral state vote mismatch, C2 and C3; C4 since 31 Dec has plain peripherals); COUNT 15 at +0x3C. Nothing moves. | The voted peripheral state registers report a disagreement as the ECC RAMs report a correction. |
| 1 Jan 2027 | Event 15 also on C4, from its voted safety blocks (heater watchdog, thermal interlock, system watchdog). Nothing moves. | C4 votes the safety blocks' state; motion and PWM stay plain so that it fits the device. |
