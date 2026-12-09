// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// ILI9341 driven by the fabric: ili9341_lcd (lib, PAL = 1) fed by test_pic. LCD on J13 (Bank3), rp_gp10 = reset in,
// LCD SPI mirrored to the RP2040, status UART to GP9.
// Pin names: fabulous/constraints.pcf. Unused pads are tied high-Z by the flow (hiz_fasm).
`default_nettype none
module ili9341_rtl #(
  parameter CLK_HZ   = 10_000_000,             // highest clock the board script uses (LCD waits)
  parameter WAIT_CYC = CLK_HZ / 1000 * 120     // sim: shorter
) (
  output wire lcd_sck,     // J13.7
  output wire lcd_sdo,     // J13.1 (LCD SDI)
  output wire lcd_dc,      // J13.2
  output wire lcd_cs_n,    // J13.4
  output wire lcd_rst_n,   // J13.3
  input  wire rp_gp10,     // reset, active low
  output wire rp_gp11,     // LCD SCK mirror
  output wire rp_gp12,     // LCD SDI mirror
  output wire rp_gp13,     // LCD CS# mirror
  output wire rp_gp9       // status UART TX (RP2040 UART1 RX)
);
  localparam RST_SYNC = 2;
  localparam [8:0] LAST_COL = 9'd319, LAST_ROW = 9'd239;
  localparam [8:0] ORIGIN = 9'd0;

  wire clk;
  (* keep *) Global_Clock clk_i (.CLK(clk));

  reg [RST_SYNC-1:0] rst_sync;
  always @(posedge clk) rst_sync <= {rst_sync[RST_SYNC-2:0], rp_gp10};
  wire rst = ~rst_sync[RST_SYNC-1];

  wire        win_stb, win_ready, idle, px_valid, px_ready, pal_we, pal_ready;
  wire [7:0]  px_idx, pal_idx;
  wire [15:0] pal_rgb565;
  ili9341_lcd #(.CLK_HZ(CLK_HZ), .WAIT_CYC(WAIT_CYC), .PAL(1'b1)) i_lcd (
    .clk(clk), .rst(rst), .init_done(), .idle(idle),
    .x0(ORIGIN), .y0(ORIGIN), .x1(LAST_COL), .y1(LAST_ROW), .win_stb(win_stb), .win_ready(win_ready),
    .px_valid(px_valid), .px_data({8'd0, px_idx}), .px_ready(px_ready),
    .pal_we(pal_we), .pal_idx(pal_idx), .pal_rgb565(pal_rgb565), .pal_ready(pal_ready),
    .cmd_valid(1'b0), .cmd_dc(1'b0), .cmd_byte(8'd0), .cmd_ready(),
    .lcd_sck(lcd_sck), .lcd_sdo(lcd_sdo), .lcd_dc(lcd_dc), .lcd_cs_n(lcd_cs_n), .lcd_rst_n(lcd_rst_n));

  test_pic i_pic (
    .clk(clk), .rst(rst), .win_stb(win_stb), .win_ready(win_ready), .idle(idle),
    .px_valid(px_valid), .px_data(px_idx), .px_ready(px_ready),
    .pal_we(pal_we), .pal_idx(pal_idx), .pal_rgb565(pal_rgb565), .pal_ready(pal_ready),
    .lcd_sck(lcd_sck), .lcd_sdo(lcd_sdo), .lcd_dc(lcd_dc), .uart_tx(rp_gp9));

  assign rp_gp11 = lcd_sck;
  assign rp_gp12 = lcd_sdo;
  assign rp_gp13 = lcd_cs_n;
endmodule
