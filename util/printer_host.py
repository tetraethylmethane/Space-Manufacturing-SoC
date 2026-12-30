#!/usr/bin/env python3
"""Send a G-code file to the printer firmware over the UART and log what it says.

The firmware (sw/c/printer, doc/chip-printer-spec.md sections 4 and 6) answers
every line with `ok` or `error: <reason>` before it reads the next, so this
sends one line, waits for the answer, and only then sends the next. Between
answers it reads telemetry records (T, P, L, F, E, H) and writes each kind to
its own CSV file, with the time on the host, in the log directory.

  python util/printer_host.py COM5 part.gcode
  python util/printer_host.py /dev/ttyUSB1 part.gcode --log logs/first-print

What it does with the answers:
  - `error: paused` (the layer inspection paused the print, spec section 5):
    asks whether to resume (M24) or stop (M112). With --on-pause it does
    not ask.
  - any other error: stops the job and sends M112, unless --keep-going.
  - nothing from the chip for --silence seconds (the T record comes every
    second): stops, since the chip is not running.
  - Ctrl-C: sends M112. The firmware reads it after the line it is busy
    with, which can be a long move or a wait for temperature; the stop
    button on the printer is the immediate stop.

Comments are stripped before sending, except `;LAYER:n`, `;LAYER:END` and
`;END`, which mark the layer changes. Needs pyserial (pip install pyserial).
"""
import argparse
import csv
import os
import sys
import time

TAGS = {
    'T': ['ms', 'hotend_c', 'bed_c', 'chamber_c', 'die_c', 'pressure_code'],
    'P': ['ms', 'a', 'b', 'z', 'e'],
    'L': ['ms', 'layer', 'net_class', 'confidence', 'check', 'action', 'coverage', 'stray', 'raised'],
    'F': ['ms', 'code', 'name', 'detail'],
    'E': ['ms'] + [f'c{i}' for i in range(16)] + ['resets', 'cause'],
    'H': ['ms', 'axis', 'trigger_steps', 'trigger_um', 'referenced'],
}


def job_lines(text):
    """The lines worth sending, without comments or blank lines."""
    for raw in text.splitlines():
        s = raw.strip()
        if s.startswith(';'):
            if s.startswith(';LAYER:') or s == ';END':
                yield s
            continue
        s = s.split(';', 1)[0].strip()
        if s:
            yield s


class Host:
    """Talks to the firmware through `port`, which needs readline() returning
    bytes (b'' on a timeout) and write(bytes), as a pyserial Serial has."""

    def __init__(self, port, logdir, silence=10.0, out=sys.stdout, clock=time.monotonic):
        self.port = port
        self.silence = silence
        self.out = out
        self.clock = clock
        os.makedirs(logdir, exist_ok=True)
        self.raw = open(os.path.join(logdir, 'session.log'), 'a', buffering=1)
        self.files = {}
        self.writers = {}
        for tag, header in TAGS.items():
            f = open(os.path.join(logdir, f'{tag}.csv'), 'a', newline='', buffering=1)
            w = csv.writer(f)
            if f.tell() == 0:
                w.writerow(['host_time'] + header)
            self.files[tag], self.writers[tag] = f, w
        self.faults = []
        self.layers = []

    def close(self):
        self.raw.close()
        for f in self.files.values():
            f.close()

    def _log(self, direction, text):
        self.raw.write(f'{time.strftime("%H:%M:%S")} {direction} {text}\n')

    def _record(self, line):
        """Logs a telemetry line; True if it was one."""
        if len(line) < 2 or line[1] != ',' or line[0] not in TAGS:
            return False
        fields = line.split(',')[1:]
        self.writers[line[0]].writerow([f'{time.time():.3f}'] + fields)
        if line[0] == 'F':
            self.faults.append(fields)
            print(f'fault: {",".join(fields[1:])}', file=self.out)
        elif line[0] == 'L':
            self.layers.append(fields)
            print(f'layer {fields[1]}: {fields[4]}, {fields[5]} '
                  f'(coverage {fields[6] if len(fields) > 6 else "?"} %)', file=self.out)
        return True

    def read_line(self):
        """The next line from the chip, or None after --silence seconds of nothing."""
        start = self.clock()
        while True:
            b = self.port.readline()
            if b:
                line = b.decode('ascii', errors='replace').strip()
                if line:
                    self._log('<', line)
                    return line
                start = self.clock()
            elif self.clock() - start > self.silence:
                return None

    def send(self, line):
        """Sends one line; returns its answer ('ok ...' or 'error: ...'), or
        None if the chip went quiet."""
        self._log('>', line)
        self.port.write((line + '\n').encode('ascii'))
        while True:
            reply = self.read_line()
            if reply is None:
                return None
            if self._record(reply):
                continue
            if reply == 'ok' or reply.startswith('ok ') or reply.startswith('error'):
                return reply
            print(f'chip: {reply}', file=self.out)  # start-up text and the like

    def wait_start(self, timeout):
        """Waits for the firmware's `start` line after a reset."""
        end = self.clock() + timeout
        while self.clock() < end:
            b = self.port.readline()
            line = b.decode('ascii', errors='replace').strip() if b else ''
            if not line:
                continue
            self._log('<', line)
            if line == 'start':
                return True
            self._record(line)
        return False

    def stop(self):
        print('sending M112', file=self.out)
        return self.send('M112')

    def run(self, lines, on_pause=None, keep_going=False, ask=input):
        """Sends the job. Returns 0 when every line was answered ok, 1 when
        the job was stopped, 2 when the chip went quiet."""
        lines = list(lines)
        i = 0
        while i < len(lines):
            line = lines[i]
            reply = self.send(line)
            if reply is None:
                print(f'no answer to "{line}" for {self.silence:.0f} s: is the board running?',
                      file=self.out)
                return 2
            if reply.startswith('ok'):
                if reply != 'ok':
                    print(reply, file=self.out)
                i += 1
                continue
            if reply == 'error: paused':
                choice = on_pause or ask('print paused by the layer inspection: [r]esume or [s]top? ')
                if choice.strip().lower().startswith('r'):
                    r = self.send('M24')
                    if r is None:
                        return 2
                    print(f'M24: {r}', file=self.out)
                    continue  # the same line again
                self.stop()
                return 1
            print(f'line {i + 1} "{line}": {reply}', file=self.out)
            if keep_going and reply != 'error: halted':
                i += 1
                continue
            if reply != 'error: halted':
                self.stop()
            return 1
        return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('port', help='serial port, e.g. COM5 or /dev/ttyUSB1')
    ap.add_argument('gcode', help='the job')
    ap.add_argument('--baud', type=int, default=115200)
    ap.add_argument('--log', default=None, help='log directory (default logs/<job>-<time>)')
    ap.add_argument('--silence', type=float, default=10.0,
                    help='seconds without a line from the chip before giving up')
    ap.add_argument('--no-wait', action='store_true',
                    help="don't wait for the firmware's start line (it is already running)")
    ap.add_argument('--on-pause', choices=['resume', 'stop'], default=None,
                    help='what to do when the inspection pauses the print, without asking')
    ap.add_argument('--keep-going', action='store_true',
                    help='carry on after an error answer (not after halted)')
    args = ap.parse_args()

    import serial  # pyserial

    with open(args.gcode) as f:
        lines = list(job_lines(f.read()))
    logdir = args.log or os.path.join(
        'logs', f'{os.path.splitext(os.path.basename(args.gcode))[0]}-{time.strftime("%Y%m%d-%H%M%S")}')
    port = serial.Serial(args.port, args.baud, timeout=0.2)
    host = Host(port, logdir, args.silence)
    print(f'{len(lines)} lines to send; logging to {logdir}')
    code = 1
    try:
        if not args.no_wait:
            print('waiting for the firmware (press reset on the board)')
            if not host.wait_start(60):
                print('no start line in 60 s')
                return 2
        t0 = time.monotonic()
        code = host.run(lines, on_pause=args.on_pause, keep_going=args.keep_going)
        print(f'{"done" if code == 0 else "stopped"} after {(time.monotonic() - t0) / 60:.1f} min, '
              f'{len(host.layers)} layers inspected, {len(host.faults)} faults')
    except KeyboardInterrupt:
        host.stop()
    finally:
        host.close()
        port.close()
    return code


if __name__ == '__main__':
    sys.exit(main())
