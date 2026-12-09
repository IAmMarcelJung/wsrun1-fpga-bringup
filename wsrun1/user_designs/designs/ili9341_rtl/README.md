# ILI9341 RTL

The fabric drives a 320x240 ILI9341 SPI display itself, no CPU: `test_pic.sv`
feeds the library `../../lib/ili9341_lcd` (palette mode, 1 GF_SRAM). It
initialises the panel, clears it and redraws a test picture every frame. After
start-up and after each frame it sends a CRC of all LCD bits to the RP2040
(UART, GPIO9), so the board script checks the output without looking at the panel.

## Display and wiring

KMRTM28028-SPI (ILI9341, 320x240, 2.8", SPI only; MISO and touch unused) on the
**bank 3** header J13 (upper row = away from the board edge): J13.1 SDI, .2 D/C,
.3 RESET, .4 CS, .5 GND, .6 VCC 3.3 V, .7 SCK, .12 LED 3.3 V.
A misplaced signal wire gives a white screen with the backlight on.

| signal                        | fabric pad             | where                      |
|-------------------------------|------------------------|----------------------------|
| LCD SDI / D/C / RESET / CS / SCK | gpio[41] / [39] / [37] / [35] / [40] | J13.1 / .2 / .3 / .4 / .7 |
| design reset in (active low)  | gpio[45]               | RP2040 GPIO10              |
| status UART TX                | gpio[46]               | RP2040 GPIO9 (UART1 RX)    |
| LCD SCK / SDI / CS mirror     | gpio[44] / [43] / [42] | RP2040 GPIO11 / 12 / 13    |

Clock: RP2040 PWM on GPIO0 (sys clock / even divider). The design pulses the LCD
reset itself; its waits fit clocks up to 10 MHz (`CLK_HZ`).

## Run

Copy `board/ili9341_rtl.py`, `board/ili9341_rtl_crc.py` and
`board/bitstreams/ili9341_rtl.bit` to the board, then:

```
import ili9341_rtl
ili9341_rtl.run()                         # 5.21 MHz, 3 frames
ili9341_rtl.run(hz=4_000_000, frames=5)   # other clock
ili9341_rtl.sweep()                       # 5.21 .. 8.93 MHz
```

Expected: `CRC ... OK` per report and `PASS 5.208 MHz ... 472 ms/frame = 2.12 fps`.
On the panel: white during start-up, black wipe, then the picture below (from
frame 1 on, green boxes show the frame number in binary).

![frame 0](expected_frame0.png)

| symptom                       | check |
|-------------------------------|-------|
| `TIMEOUT after 0`             | configuration, clock or reset (GPIO10) |
| CRCs OK, panel white          | wires / J13 / panel (try `../ili9341_pass`) |
| CRCs OK, picture wrong        | pads or wires between fabric and panel |
| `CRC ... WRONG`               | fabric timing at this clock (lower it) |

Simulation: `make sim` (iverilog on `PATH`) checks the start-up and two frame
CRCs against `board/ili9341_rtl_crc.py` and prints the clk counts the board
script uses.

## Timing

nextpnr reports 5.25 MHz for this build; `run()` uses 5.21 MHz.

- nextpnr's Fmax is conservative: designs ran 1.6-2.2x faster on the chip
  (the predecessor of this design, without the lib: PASS up to 8.1 MHz). At or below it is safe.
- Not modelled: MUX4/MUX8 paths and clock skew between tile rows.
- Need more speed? Sweep on the board, run >= 10-15 % below the first fail.

The bitstream in this repo is **not board-tested yet**.
