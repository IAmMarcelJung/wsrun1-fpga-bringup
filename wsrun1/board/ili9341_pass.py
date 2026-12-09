# SPDX-FileCopyrightText: 2026 Marcel Jung
# SPDX-License-Identifier: Apache-2.0
# ili9341_pass: load the pass-through bitstream, then run the ILI9341 on J13 (Bank3) from the RP2040 (SPI1) through
# the fabric. Draws four bands, top to bottom: red, green, blue, white.
#   import ili9341_pass; ili9341_pass.run()          # 10 MHz SPI
#   ili9341_pass.run(baud=1_000_000, load=False)      # slower, bitstream already loaded
import time
from machine import Pin, SPI
from utils import upload_bitstream, wait_config_done

BITSTREAM = "bitstreams/ili9341_pass.bit"
FABRIC_CLK = 1_000_000            # design has no clock
PIN_CS, PIN_SCK, PIN_MOSI, PIN_DC, PIN_RST = 9, 10, 11, 12, 13
SPI_ID = 1                        # GP10 = SPI1 SCK, GP11 = SPI1 TX
BAUD = 10_000_000                 # ILI9341 write cycle >= 100 ns

LCD_W, LCD_H = 320, 240
CMD_SWRESET, CMD_SLPOUT, CMD_DISPON = 0x01, 0x11, 0x29
CMD_CASET, CMD_PASET, CMD_RAMWR = 0x2A, 0x2B, 0x2C
CMD_MADCTL, CMD_COLMOD = 0x36, 0x3A
MADCTL_LANDSCAPE_BGR = b"\x28"
COLMOD_RGB565 = b"\x55"
RST_LOW_MS = 20
STARTUP_MS = 150                  # >= 120 ms after reset / SWRESET / SLPOUT
DISPON_MS = 20

RED, GREEN, BLUE, WHITE = b"\xf8\x00", b"\x07\xe0", b"\x00\x1f", b"\xff\xff"   # RGB565, MSB first
BANDS = (RED, GREEN, BLUE, WHITE)
ROWS_PER_CHUNK = 4
BYTE_MASK = 0xFF
BYTE_BITS = 8


def _be16(v):
    return bytes([v >> BYTE_BITS, v & BYTE_MASK])


def cmd(spi, cs, dc, c, data=b""):
    dc.value(0); cs.value(0); spi.write(bytes([c])); cs.value(1)
    if data:
        dc.value(1); cs.value(0); spi.write(data); cs.value(1)


def fill(spi, cs, dc, y0, h, color):
    """rows y0 .. y0 + h - 1 (h multiple of ROWS_PER_CHUNK) in one colour"""
    cmd(spi, cs, dc, CMD_CASET, _be16(0) + _be16(LCD_W - 1))
    cmd(spi, cs, dc, CMD_PASET, _be16(y0) + _be16(y0 + h - 1))
    dc.value(0); cs.value(0); spi.write(bytes([CMD_RAMWR])); dc.value(1)
    chunk = color * (LCD_W * ROWS_PER_CHUNK)
    for _ in range(h // ROWS_PER_CHUNK):
        spi.write(chunk)
    cs.value(1)


def run(baud=BAUD, load=True):
    if load:
        # upload_bitstream keeps GP8-13 as inputs: the LCD lines are driven only after configuration
        upload_bitstream(BITSTREAM, FABRIC_CLK)
        wait_config_done()
        print("config done")
    cs = Pin(PIN_CS, Pin.OUT, value=1)
    dc = Pin(PIN_DC, Pin.OUT, value=1)
    rst = Pin(PIN_RST, Pin.OUT, value=1)
    spi = SPI(SPI_ID, baudrate=baud, polarity=0, phase=0, sck=Pin(PIN_SCK), mosi=Pin(PIN_MOSI))
    rst.value(0); time.sleep_ms(RST_LOW_MS); rst.value(1); time.sleep_ms(STARTUP_MS)
    cmd(spi, cs, dc, CMD_SWRESET); time.sleep_ms(STARTUP_MS)
    cmd(spi, cs, dc, CMD_SLPOUT); time.sleep_ms(STARTUP_MS)
    cmd(spi, cs, dc, CMD_COLMOD, COLMOD_RGB565)
    cmd(spi, cs, dc, CMD_MADCTL, MADCTL_LANDSCAPE_BGR)
    cmd(spi, cs, dc, CMD_DISPON); time.sleep_ms(DISPON_MS)
    band_h = LCD_H // len(BANDS)
    for i, color in enumerate(BANDS):
        fill(spi, cs, dc, i * band_h, band_h, color)
    print("LCD drawn, SPI %d Hz" % baud)
