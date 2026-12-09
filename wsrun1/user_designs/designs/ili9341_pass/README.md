# ILI9341 Pass-Through

Wires only (no clock, no logic): the board RP2040 drives a 320x240 ILI9341 SPI
display through the fabric. Use it to check the display and wiring before a
design drives the display itself (`../ili9341_rtl`).

## Display and wiring

KMRTM28028-SPI (ILI9341, 320x240, 2.8", SPI only; MISO and touch unused) on
the **bank 3** header J13. Upper row = away from the board edge:

| J13 | display      | J13 | display     |
|-----|--------------|-----|-------------|
| 1   | SDI (MOSI)   | 7   | SCK         |
| 2   | D/C          | 8-11| -           |
| 3   | RESET        |     |             |
| 4   | CS           |     |             |
| 5   | GND          |     |             |
| 6   | VCC (3.3 V)  | 12  | LED (3.3 V) |

A misplaced signal wire gives a white screen with the backlight on.

## Pinout

| signal     | RP2040 | fabric in | fabric out | J13 |
|------------|--------|-----------|------------|-----|
| CS         | GPIO9  | gpio[46]  | gpio[35]   | 4   |
| SCK        | GPIO10 | gpio[45]  | gpio[40]   | 7   |
| SDI (MOSI) | GPIO11 | gpio[44]  | gpio[41]   | 1   |
| D/C        | GPIO12 | gpio[43]  | gpio[39]   | 2   |
| RESET      | GPIO13 | gpio[42]  | gpio[37]   | 3   |

GPIO10/11 = RP2040 SPI1. Unused pads are tied high-Z by the flow.
LCD settings: MADCTL `0x28`, COLMOD `0x55` (RGB565, MSB first, `0xF800` = red).

## Run

Copy `board/ili9341_pass.py` and `board/bitstreams/ili9341_pass.bit` to the
board, then:

```
import ili9341_pass
ili9341_pass.run()                            # 10 MHz SPI: red, green, blue, white bands
ili9341_pass.run(baud=1_000_000, load=False)  # slower, bitstream already loaded
```

## Status

Same design built with our own flow: PASS on chip 1 at 1, 10 and 20 MHz SPI.
The bitstream in this repo is **not board-tested yet**.
