// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// ILI9341 pass-through: RP2040 GPIO9-13 -> LCD on J13 (Bank3), wires only (no clock, no logic).
// The RP2040 runs the display itself (board/ili9341_pass.py). Pin names: fabulous/constraints.pcf.
// Unused pads are tied high-Z by the flow (hiz_fasm).
`default_nettype none
module ili9341_pass (
  input  wire rp_gp9,      // SPI1 CSn
  input  wire rp_gp10,     // SPI1 SCK
  input  wire rp_gp11,     // SPI1 TX
  input  wire rp_gp12,     // D/C
  input  wire rp_gp13,     // RESET#
  output wire lcd_cs_n,    // J13.4
  output wire lcd_sck,     // J13.7
  output wire lcd_sdo,     // J13.1 (LCD SDI)
  output wire lcd_dc,      // J13.2
  output wire lcd_rst_n    // J13.3
);
  assign lcd_cs_n  = rp_gp9;
  assign lcd_sck   = rp_gp10;
  assign lcd_sdo   = rp_gp11;
  assign lcd_dc    = rp_gp12;
  assign lcd_rst_n = rp_gp13;
endmodule
