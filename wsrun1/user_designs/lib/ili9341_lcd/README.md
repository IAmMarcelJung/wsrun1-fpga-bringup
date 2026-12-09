# ili9341_lcd

Write-only ILI9341 SPI driver for the fabric: panel init, window, pixel stream.
SPI mode 0, MSB first, SCK = clk / 2, CS# low after reset. Example:
`../../designs/ili9341_rtl`.

## Interface

| port | dir | meaning |
|------|-----|---------|
| `clk`, `rst` | in | `rst` synchronous, active high (synchronise a pin reset yourself) |
| `init_done`, `idle` | out | init finished; nothing in flight, SPI quiet (`idle` registered) |
| `x0 y0 x1 y1` [8:0], `win_stb` / `win_ready` | in / out | window, inclusive; hold until `win_ready` is back |
| `px_valid` / `px_ready`, `px_data` [15:0] | in / out | pixel: RGB565 (`PAL=0`) or index in [7:0] (`PAL=1`) |
| `pal_we` / `pal_ready`, `pal_idx`, `pal_rgb565` | in / out | palette write (`PAL=1`); hold until `pal_ready` |
| `cmd_valid` / `cmd_ready`, `cmd_dc`, `cmd_byte` | in / out | raw byte (D/C 0 = command), only while `px_valid` = 0 |
| `lcd_sck lcd_sdo lcd_dc lcd_cs_n lcd_rst_n` | out | panel pins |

| parameter | default | |
|-----------|---------|-|
| `CLK_HZ` | 10 MHz | highest clock the design runs at; waits are long enough up to it |
| `WAIT_CYC` | 120 ms of `CLK_HZ` | long wait (sim: small) |
| `PAL` | 1 | 1: 256 x RGB565 palette in one GF_SRAM; 0: RGB565 in, no SRAM |
| `MADCTL` | `0x28` | landscape, BGR |

## Timing

- After `rst`: `lcd_rst_n` low for a short wait, short wait, SWRESET, long
  wait, SLPOUT, long wait, MADCTL, COLMOD `0x55`, DISPON, then `init_done`.
  Long = 2^ceil(log2(`WAIT_CYC`)) clk (>= 120 ms), short = long / 16 (>= 7.5 ms);
  waits start after the last bit of the previous byte.
- `win_stb` while `win_ready`: CASET x0 x1, PASET y0 y1, RAMWR (hi byte first),
  then `px_ready` goes high. Pixels go out until the next `win_stb`; the lib does
  not count them, so send exactly the window's pixels.
- A pixel = 2 bytes = 32 clk. With `px_valid` held high the bytes go out back to
  back. `px_ready` is low for at least 16 clk after each accept.
- Pending bytes go out in the order pixel, window, raw: a window strobed
  during a pixel goes out after it.
- `PAL=1`: a palette write takes 2 clk (hi, lo); entries are only written while
  no pixel is in flight (load them before the first window).

## Resources

yosys LUT / FF (fabric: 480 LC, 1 LUT4 + 1 FF each), `CLK_HZ` 10 MHz:

| configuration | LUT | FF | GF_SRAM |
|---------------|-----|----|---------|
| `PAL=1`, all ports used | 179 | 74 | 1 |
| `PAL=0`, all ports used | 162 | 71 | 0 |
| as in `ili9341_rtl` (`PAL=1`, constant window, raw port off) | 150 | 73 | 1 |

The wait counter is ~22 of these (log2 of `CLK_HZ`).

## Use in a design

In the design's `Makefile` (paths relative to `designs/<name>/`):

```
RTL = my_top.sv ../../lib/ili9341_lcd/ili9341_lcd.sv
```

Tie unused inputs to 0 (`cmd_valid`, `pal_we` with `PAL=0`): yosys removes that logic.

## Test

`make sim` (iverilog): SPI decoder checks init bytes, order and waits, window
bytes, pixels for `PAL=0` and `PAL=1`, random gaps, a full-rate burst, a window
during a pixel, raw bytes, a palette rewrite. `make stat`: yosys counts
(default parameters). iverilog is not in the flake (use one on `PATH`, e.g.
oss-cad-suite); yosys comes from `nix develop ../..`.
