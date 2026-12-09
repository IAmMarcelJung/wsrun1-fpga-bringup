// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// ili9341_lcd: ILI9341 SPI write-only driver (mode 0, MSB first, SCK = clk / 2, CS# low after reset).
// After rst: panel init (reset pulse, SWRESET, SLPOUT, MADCTL, COLMOD = RGB565, DISPON) -> init_done.
// win_stb (while win_ready) -> CASET x0 x1, PASET y0 y1, RAMWR, then pixels on px_valid / px_ready until the next
// win_stb. PAL = 1: px_data[7:0] = index into a 256 x RGB565 palette (one GF_SRAM, written by pal_*).
// PAL = 0: px_data = RGB565. The window is not counted: send exactly its pixels, or a new window.
// cmd_*: raw byte (D/C = cmd_dc) after init, between pixels (only while px_valid = 0).
// rst: synchronous, active high.
`default_nettype none
module ili9341_lcd #(
  parameter       CLK_HZ   = 10_000_000,             // highest clk the design runs at (wait lengths)
  parameter       WAIT_CYC = CLK_HZ / 1000 * 120,    // long wait >= 120 ms; short wait = 1/16 (>= 7.5 ms)
  parameter [0:0] PAL      = 1'b1,
  parameter [7:0] MADCTL   = 8'h28                   // memory access control: landscape, BGR
) (
  input  wire        clk,
  input  wire        rst,
  output wire        init_done,
  output reg         idle,         // init done, no window / pixel / byte in flight, SPI quiet (registered)
  // window (inclusive); hold x0..y1 until win_ready is back
  input  wire [8:0]  x0, y0, x1, y1,
  input  wire        win_stb,
  output wire        win_ready,
  // pixels
  input  wire        px_valid,
  input  wire [15:0] px_data,
  output wire        px_ready,
  // palette (PAL = 1): hold until pal_ready
  input  wire        pal_we,
  input  wire [7:0]  pal_idx,
  input  wire [15:0] pal_rgb565,
  output wire        pal_ready,
  // raw byte
  input  wire        cmd_valid,
  input  wire        cmd_dc,       // 0 command, 1 data
  input  wire [7:0]  cmd_byte,
  output wire        cmd_ready,
  // panel
  output wire        lcd_sck,
  output wire        lcd_sdo,
  output reg         lcd_dc,
  output reg         lcd_cs_n,
  output reg         lcd_rst_n
);
  localparam [7:0] CMD_SWRESET = 8'h01, CMD_SLPOUT = 8'h11, CMD_DISPON = 8'h29;
  localparam [7:0] CMD_CASET = 8'h2A, CMD_PASET = 8'h2B, CMD_RAMWR = 8'h2C;
  localparam [7:0] CMD_MADCTL = 8'h36, CMD_COLMOD = 8'h3A, COLMOD_RGB565 = 8'h55;
  localparam DC_CMD = 1'b0, DC_DATA = 1'b1;
  localparam [4:0] HALF_BITS = 5'd16;                // 8 bits x 2 SCK phases
  localparam [4:0] LAST_FREE = 5'd2;                 // cnt <= 2 now: cnt <= 1 next clk
  localparam WW = $clog2(WAIT_CYC);                  // long wait = 2^WW clk
  localparam SHORT_DIV_LOG2 = 4;
  localparam [1:0] CRD_X0 = 2'd0, CRD_X1 = 2'd1, CRD_Y0 = 2'd2, CRD_Y1 = 2'd3;
  localparam CRD_HI = 1'b0, CRD_LO = 1'b1;

  // ---------------- microcode: one word per step, registered (uv = 0 the clk after pc moves)
  localparam PCW = 5, N_UC = 1 << PCW;
  localparam [PCW-1:0] PC_IDLE = 5'd11, PC_WIN = 5'd12;
  localparam N_FLAGS = 8, UCW = N_FLAGS + 8;
  function automatic [UCW-1:0] w_byte(input dc, input [7:0] b);   // flags: byte dc crd wait short rst idle pix
    w_byte = {1'b1, dc, 6'b000000, b};
  endfunction
  function automatic [UCW-1:0] w_crd(input [1:0] c, input lo);
    w_crd = {1'b1, DC_DATA, 1'b1, 5'b00000, 5'd0, c, lo};
  endfunction
  localparam [UCW-1:0] W_LONG = {3'b000, 5'b10000, 8'h00}, W_SHORT = {3'b000, 5'b11000, 8'h00},
                       W_RST = {3'b000, 5'b11100, 8'h00}, W_IDLE = {3'b000, 5'b00010, 8'h00},
                       W_PIX = {3'b000, 5'b00001, 8'h00};
  function automatic [UCW-1:0] uc(input integer a);
    case (a)
      0:  uc = W_RST;                            // lcd_rst_n low
      1:  uc = W_SHORT;
      2:  uc = w_byte(DC_CMD, CMD_SWRESET);
      3:  uc = W_LONG;
      4:  uc = w_byte(DC_CMD, CMD_SLPOUT);
      5:  uc = W_LONG;
      6:  uc = w_byte(DC_CMD, CMD_MADCTL);
      7:  uc = w_byte(DC_DATA, MADCTL);
      8:  uc = w_byte(DC_CMD, CMD_COLMOD);
      9:  uc = w_byte(DC_DATA, COLMOD_RGB565);
      10: uc = w_byte(DC_CMD, CMD_DISPON);
      11: uc = W_IDLE;                           // PC_IDLE
      12: uc = w_byte(DC_CMD, CMD_CASET);        // PC_WIN
      13: uc = w_crd(CRD_X0, CRD_HI);
      14: uc = w_crd(CRD_X0, CRD_LO);
      15: uc = w_crd(CRD_X1, CRD_HI);
      16: uc = w_crd(CRD_X1, CRD_LO);
      17: uc = w_byte(DC_CMD, CMD_PASET);
      18: uc = w_crd(CRD_Y0, CRD_HI);
      19: uc = w_crd(CRD_Y0, CRD_LO);
      20: uc = w_crd(CRD_Y1, CRD_HI);
      21: uc = w_crd(CRD_Y1, CRD_LO);
      22: uc = w_byte(DC_CMD, CMD_RAMWR);
      default: uc = W_PIX;
    endcase
  endfunction
  function automatic [N_UC*UCW-1:0] uc_all(input integer unused);
    integer a;
    for (a = 0; a < N_UC; a++) uc_all[a*UCW +: UCW] = uc(a);
  endfunction
  localparam [N_UC*UCW-1:0] UCODE = uc_all(0);

  reg [PCW-1:0] pc;
  reg uv;
  reg op_byte, op_dc, op_crd, op_wait, op_short, op_rst, op_idle, op_pix;
  reg [7:0] op_val;
  always @(posedge clk) {op_byte, op_dc, op_crd, op_wait, op_short, op_rst, op_idle, op_pix, op_val} <=
                        UCODE[pc*UCW +: UCW];

  // ---------------- SPI shifter: a byte loads while free (idle or last half-bit)
  reg [4:0] cnt;
  reg [7:0] sh;
  reg free;                                          // = cnt <= 1, registered
  assign lcd_sck = cnt[0];                           // high on odd counts: panel samples sh[7]
  assign lcd_sdo = sh[7];

  // ---------------- pixel path
  wire       pend;                                   // pixel bytes not yet in the shifter
  wire       ld_px;                                  // shifter <= px_byte
  wire [7:0] px_byte;
  wire       pix_ok = uv & op_pix;
  wire       px_hs = px_valid & px_ready;
  generate if (PAL) begin : g_pal
    // px_hs -> rd (SRAM reads {idx,0}) -> hp: hi in q -> ld hi (SRAM reads {idx,1}) -> lp: lo in q -> ld lo
    // palette entry k = {k,0} hi, {k,1} lo; a write takes 2 clk (hi, then lo + pal_ready)
    reg [7:0] pidx;
    reg rd, hp, lp, pp;
    wire [7:0] q;
    wire pal_go = pal_we & ~pend;
    assign pend      = rd | hp | lp;
    assign px_ready  = pix_ok & ~pend;
    assign pal_ready = pal_go & pp;
    assign ld_px     = free & (hp | lp);
    assign px_byte   = q;
    always @(posedge clk) begin
      if (px_hs) pidx <= px_data[7:0];
      if (rst) {rd, hp, lp, pp} <= 4'b0000;
      else begin
        rd <= px_hs;
        if (rd) hp <= 1'b1;
        else if (ld_px) hp <= 1'b0;
        if (ld_px) lp <= hp;
        if (pal_go) pp <= ~pp;
      end
    end
    wire [8:0] a = pal_go ? {pal_idx, pp} : {pidx, hp};
    wire [7:0] d = pp ? pal_rgb565[7:0] : pal_rgb565[15:8];
    GF_SRAM_512x8 i_pal (
      .A0(a[0]), .A1(a[1]), .A2(a[2]), .A3(a[3]), .A4(a[4]), .A5(a[5]), .A6(a[6]), .A7(a[7]), .A8(a[8]),
      .WEN0(1'b0), .WEN1(1'b0), .WEN2(1'b0), .WEN3(1'b0), .WEN4(1'b0), .WEN5(1'b0), .WEN6(1'b0), .WEN7(1'b0),
      .D0(d[0]), .D1(d[1]), .D2(d[2]), .D3(d[3]), .D4(d[4]), .D5(d[5]), .D6(d[6]), .D7(d[7]),
      .GWEN(~pal_go), .CEN(~(pal_go | rd | (hp & free))),
      .Q0(q[0]), .Q1(q[1]), .Q2(q[2]), .Q3(q[3]), .Q4(q[4]), .Q5(q[5]), .Q6(q[6]), .Q7(q[7]));
  end else begin : g_rgb
    // px_hs loads the hi byte straight into the shifter, lo waits in lo_b
    reg [7:0] lo_b;
    reg lp;
    assign pend      = lp;
    assign px_ready  = pix_ok & ~lp & free;
    assign pal_ready = 1'b0;
    assign ld_px     = px_hs | (free & lp);
    assign px_byte   = lp ? lo_b : px_data[15:8];
    always @(posedge clk) begin
      if (px_hs) lo_b <= px_data[7:0];
      if (rst) lp <= 1'b0;
      else if (ld_px) lp <= ~lp;
    end
  end endgenerate

  // ---------------- byte sources: pixel > microcode > raw
  wire seq_ok = uv & (op_idle | op_pix);             // waiting for a window / pixels
  wire ld_seq = free & uv & op_byte & ~pend;
  assign cmd_ready = free & seq_ok & ~pend & ~px_valid;
  wire ld_cmd = cmd_valid & cmd_ready;
  wire [8:0] crd = op_val[2:1] == CRD_X0 ? x0 : op_val[2:1] == CRD_X1 ? x1 : op_val[2:1] == CRD_Y0 ? y0 : y1;
  wire [7:0] crd_byte = op_val[0] == CRD_LO ? crd[7:0] : {7'd0, crd[8]};
  wire [7:0] seq_byte = op_crd ? crd_byte : op_val;

  always @(posedge clk) begin
    if (rst) cnt <= 5'd0;
    else if (ld_px | ld_seq | ld_cmd) cnt <= HALF_BITS;
    else if (|cnt) cnt <= cnt - 5'd1;
    free <= rst | (~(ld_px | ld_seq | ld_cmd) & (cnt <= LAST_FREE));
    if (ld_px) begin sh <= px_byte; lcd_dc <= DC_DATA; end
    else if (ld_seq) begin sh <= seq_byte; lcd_dc <= op_dc; end
    else if (ld_cmd) begin sh <= cmd_byte; lcd_dc <= cmd_dc; end
    else if (cnt[0]) sh <= {sh[6:0], 1'b0};
  end

  // ---------------- sequencer
  reg [WW:0] wc;                                     // wait clk, from the end of the last byte
  reg done_r;
  wire wait_end = uv & op_wait & (op_short ? wc[WW-SHORT_DIV_LOG2] : wc[WW]);
  assign win_ready = seq_ok;
  wire win_go = win_stb & win_ready;
  wire step = ld_seq | wait_end;
  always @(posedge clk) begin
    if (~(uv & op_wait)) wc <= '0;                   // cleared in the uv = 0 clk after a step
    else if (~|cnt) wc <= wc + 1'b1;
    lcd_cs_n  <= rst;
    idle      <= ~rst & seq_ok & ~pend & ~|cnt & ~(px_hs | win_go | ld_cmd);   // never late going low
    lcd_rst_n <= ~(rst | op_rst);
    if (rst) begin
      pc <= '0; uv <= 1'b0; done_r <= 1'b0;
    end else begin
      if (win_go) pc <= PC_WIN;
      else if (step) pc <= pc + 1'b1;
      uv <= ~(win_go | step);
      if (uv & op_idle) done_r <= 1'b1;
    end
  end
  assign init_done = done_r | seq_ok;
endmodule
