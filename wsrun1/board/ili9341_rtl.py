# SPDX-FileCopyrightText: 2026 Marcel Jung
# SPDX-License-Identifier: Apache-2.0
# ili9341_rtl: load the bitstream (the fabric drives the ILI9341 on J13 Bank3 itself), clock the fabric from the PWM,
# release reset (the design pulses the LCD reset) and check the fabric's reports on UART1 RX (GP9): one after start-up + clear, then one
# per picture frame, each with the CRC of the bits the fabric put on the LCD wires.
#   import ili9341_rtl; ili9341_rtl.run()          # at or below the nextpnr Fmax (SAFE_HZ), 3 frames
#   ili9341_rtl.run(hz=6_000_000, frames=5)         # other clock: sys clock / even divider (50 % duty), <= hz
#   ili9341_rtl.sweep()                             # SAFE_HZ, then upwards; one line per clock; ends at SAFE_HZ
import time
import machine
from machine import Pin, UART
from utils import upload_bitstream, wait_config_done
import ili9341_rtl_crc as tab

BITSTREAM = "bitstreams/ili9341_rtl.bit"
PIN_CLK = 0                       # project clock (PWM)
PIN_RST_N = 10                    # rp_gp10 -> design reset
PIN_UART_TX = 8                   # UART1 TX -> gpio[47] (high-Z in the design)
PIN_UART_RX = 9                   # UART1 RX <- gpio[46] = status UART
UART_ID = 1
UART_RXBUF = 1024
BAUD_DIV = 16                     # test_pic BAUD_DIV: UART baud = fabric clock / 16
PWM_DUTY = 32768                  # 50 %
SAFE_HZ = 5_250_000               # nextpnr Fmax of the committed bitstream
SWEEP_DIVS = (24, 22, 20, 18, 16, 14)   # at 125 MHz: 5.21 5.68 6.25 6.94 7.81 8.93 MHz (<= CLK_HZ 10 MHz)
FRAMES = 3
RST_MS = 10
MS = 1000
MHZ = 1e6
SCK_DIV = 2                       # LCD SCK = fabric clock / 2

MAGIC, TRAIL, KIND_FRAME = 0xA4, 0x5A, 1  # report: MAGIC | kind, frame, crc lo, crc hi, TRAIL
REP_BYTES = 5
FRAME_MOD = 256
BYTE_BITS = 8
# clk per segment (testbench, check_sim.py): start-up = 2 long + 2 short LCD waits (ili9341_lcd at CLK_HZ = 10 MHz)
# + init bytes, window, clear, report; picture frame (+ report)
LONG_WAIT_CLKS = 1 << 21
SHORT_WAIT_CLKS = LONG_WAIT_CLKS >> 4
START_REST_CLKS = 2_458_694
START_CLKS = 2 * LONG_WAIT_CLKS + 2 * SHORT_WAIT_CLKS + START_REST_CLKS
FRAME_CLKS = 2_458_581
TIMEOUT_MARGIN = 3


def set_clock(div):
    """fabric clock = sys clock / div (even div: 50 % duty); returns the clock in Hz"""
    return machine.PWM(Pin(PIN_CLK), freq=machine.freq() // div, duty_u16=PWM_DUTY).freq()


def div_for(hz):
    """smallest even divider with sys clock / div <= hz"""
    d = -(-machine.freq() // hz)
    return d + (d & 1)


def _uart(f):
    return UART(UART_ID, baudrate=f // BAUD_DIV, tx=Pin(PIN_UART_TX), rx=Pin(PIN_UART_RX), rxbuf=UART_RXBUF)


class Reports:
    """5-byte reports from the UART byte stream; bytes outside a frame are counted as junk."""

    def __init__(self):
        self.buf = bytearray()
        self.junk = 0

    def feed(self, data):
        out = []
        self.buf += data
        while len(self.buf) >= REP_BYTES:
            b = self.buf
            if b[0] & ~KIND_FRAME == MAGIC and b[REP_BYTES - 1] == TRAIL:
                out.append((b[0] & KIND_FRAME, b[1], b[2] | b[3] << BYTE_BITS))
                self.buf = b[REP_BYTES:]
            else:
                self.junk += 1
                self.buf = b[1:]
        return out


def measure(f, frames=FRAMES, verbose=True):
    """fabric at clock f (already set): reset, start, collect the start report + `frames` frame reports.
    Returns (ok, ms per frame or None, lines)."""
    rst = Pin(PIN_RST_N, Pin.OUT, value=0)
    uart = _uart(f)
    time.sleep_ms(RST_MS)
    while uart.any():
        uart.read()
    rst.value(1)
    t0 = time.ticks_ms()
    limit = TIMEOUT_MARGIN * (START_CLKS + frames * FRAME_CLKS) * MS // f
    p = Reports()
    n, ok, t_frames, lines = 0, True, [], []
    while n <= frames:
        if time.ticks_diff(time.ticks_ms(), t0) > limit:
            lines.append("TIMEOUT after %d of %d reports" % (n, frames + 1))
            ok = False
            break
        data = uart.read()
        if not data:
            time.sleep_ms(1)
            continue
        t = time.ticks_diff(time.ticks_ms(), t0)
        for kind, fr, crc in p.feed(data):
            if n == 0:
                want = (0, 0, tab.CRC_START)
                what = "start-up + clear"
            else:
                want = (KIND_FRAME, (n - 1) % FRAME_MOD, tab.CRC_FRAME[(n - 1) % FRAME_MOD])
                what = "frame %d" % (n - 1)
                t_frames.append(t)
            good = (kind, fr, crc) == want
            ok = ok and good
            res = "OK" if good else "WRONG (kind %d frame %d, want kind %d frame %d CRC %04x)" % (
                kind, fr, want[0], want[1], want[2])
            lines.append("%s: CRC %04x %s, %d ms" % (what, crc, res, t))
            if verbose:
                print("  " + lines[-1])
            n += 1
            if n > frames:
                break
    if p.junk:
        lines.append("%d junk bytes on the UART" % p.junk)
        ok = False
    ms = (t_frames[-1] - t_frames[0]) / (len(t_frames) - 1) if len(t_frames) > 1 else None
    return ok, ms, lines


def _summary(f, ok, ms):
    model = FRAME_CLKS * MS / f
    s = "%s %.3f MHz (SPI %.2f MHz)" % ("PASS" if ok else "FAIL", f / MHZ, f / SCK_DIV / MHZ)
    if ms:
        s += ": %.0f ms/frame = %.2f fps (clk count: %.0f ms)" % (ms, MS / ms, model)
    return s


def _load(bitstream, div):
    # upload_bitstream keeps GP8-13 as inputs; measure() then holds reset low before the design starts for real
    upload_bitstream(bitstream, machine.freq() // div)
    wait_config_done()
    return set_clock(div)


def run(hz=SAFE_HZ, frames=FRAMES, bitstream=BITSTREAM):
    """load, start at sys clock / div_for(hz), check the start report and `frames` frames; the picture keeps
    streaming."""
    f = _load(bitstream, div_for(hz))
    print("config done: %s, fabric clock %.3f MHz" % (bitstream, f / MHZ))
    ok, ms, lines = measure(f, frames)
    for line in lines:
        if "CRC" not in line:           # report lines are printed already
            print("  " + line)
    print(_summary(f, ok, ms))
    return ok


def sweep(divs=SWEEP_DIVS, frames=FRAMES, bitstream=BITSTREAM):
    """load once, then per clock: reset (redraws from a cleared panel), check; one line per clock. Ends at SAFE_HZ."""
    _load(bitstream, divs[0])
    print("config done: %s" % bitstream)
    res = []
    for div in divs:
        f = set_clock(div)
        ok, ms, lines = measure(f, frames, verbose=False)
        print(_summary(f, ok, ms))
        if not ok:
            for line in lines:
                if "OK," not in line:
                    print("  " + line)
        res.append((f, ok))
    f = set_clock(div_for(SAFE_HZ))
    measure(f, 0, verbose=False)
    print("back at %.3f MHz, picture streaming" % (f / MHZ))
    return res
