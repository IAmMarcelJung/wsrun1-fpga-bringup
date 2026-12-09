// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// test_pic: drives ili9341_lcd (PAL = 1): palette load, full-screen window, one black frame (clear), then the test
// picture forever (lcd_test picture + 8 boxes showing the frame number). After each segment (init + clear, then each
// frame) a report goes out on a UART: A4 | kind, frame, CRC lo, CRC hi, 5A. CRC-16/CCITT of the LCD bits ({D/C, SDO}
// at each SCK rise): the RP2040 checks the panel bit stream without a camera.
// Fabric routing costs ~20 ns per LUT hop: counter compares and pixel index stages are registered. The lib accepts at
// most one pixel per 16 clk, so the index pipeline (5 clk after an accept) is always current.
`default_nettype none
module test_pic #(
  parameter BAUD_DIV = 16          // clk per UART bit, power of 2
) (
  input  wire        clk,
  input  wire        rst,
  // ili9341_lcd
  output wire        win_stb,
  input  wire        win_ready,
  input  wire        idle,
  output wire        px_valid,
  output reg  [7:0]  px_data,
  input  wire        px_ready,
  output wire        pal_we,
  output wire [7:0]  pal_idx,
  output wire [15:0] pal_rgb565,
  input  wire        pal_ready,
  input  wire        lcd_sck,      // for the CRC
  input  wire        lcd_sdo,
  input  wire        lcd_dc,
  output wire        uart_tx
);
  // palette entry {R, G, B, level}: each enabled channel at level (5 bits; green level * 63 / 31): ramps, bars at full
  localparam [2:0] M_R = 3'b100, M_G = 3'b010, M_B = 3'b001, M_W = 3'b111;
  localparam [4:0] LVL_FULL = 5'd31;
  localparam [7:0] IDX_WHITE = {M_W, LVL_FULL}, IDX_GREEN = {M_G, LVL_FULL}, IDX_BLACK = 8'd0;
  // x = 10 xstep + xs10 (32 ramp steps, bar = xstep / 4); y = 20 yblk + ys20 (header 0-1, bars 2-7, ramps 8-11)
  localparam [3:0] XS_LAST = 4'd9;
  localparam [4:0] XSTEP_LAST = 5'd31, YS_LAST = 5'd19;
  localparam [3:0] YBLK_LAST = 4'd11, YBLK_BARS = 4'd2, YBLK_RAMPS = 4'd8;
  localparam [3:0] BORDER = 4'd2;                          // px, < 10
  localparam [4:0] BORDER_Y = 5'd2;
  localparam [3:0] BORDER_X_HI = 4'd10 - BORDER;           // xs10 >= this in the last xstep
  localparam [4:0] BORDER_Y_HI = 5'd20 - BORDER_Y;
  // text "TOP LEFT": 5x7 glyphs, 6 px advance, scale 3, top left at (8, 9)
  localparam [3:0] TEXT_X = 4'd8;                          // < 10: inside xstep 0
  localparam [4:0] TEXT_Y = 5'd9;                          // < 20: inside yblk 0
  localparam [1:0] SCALE_LAST = 2'd2;
  localparam [2:0] GLYPH_W = 3'd5, ADV_LAST = 3'd5, GLYPH_H_LAST = 3'd6, CHARS_LAST = 3'd7;
  // frame number boxes: bit 7..0 at xstep 16, 18, .. 30 (10 px wide), rows 12..27
  localparam [4:0] BOX_Y0 = 5'd12, BOX_Y1_NEXT = 5'd8;     // yblk 0 from ys20 12, yblk 1 below ys20 8

  function automatic below(input [4:0] v, input [4:0] c);   // v < c, as LUTs (no carry chain)
    integer i;
    reg done;
    begin
      below = 1'b0; done = 1'b0;
      for (i = 4; i >= 0; i--)
        if (!done && v[i] != c[i]) begin below = c[i]; done = 1'b1; end
    end
  endfunction

  // ---------------- state (one-hot): palette, window, pixels, drain (last bytes on the wire), report
  reg s_pal, s_win, s_px, s_drain, s_tx;
  reg cleared;                 // the clear frame is out
  reg [7:0] fr;                // picture frame number
  reg [7:0] k;                 // palette entry
  reg k_last;
  assign pal_we   = s_pal;
  assign win_stb  = s_win;
  assign px_valid = s_px;
  assign pal_idx  = k;

  // ---------------- palette entry k
  wire [4:0] lvl = k[4:0];
  assign pal_rgb565 = {lvl & {5{k[7]}}, {lvl, &lvl} & {6{k[6]}}, lvl & {5{k[5]}}};

  // ---------------- pixel position: counters, registered compare flags
  reg [3:0] xs10, yblk;
  reg [4:0] xstep, ys20;
  reg tx_on, ty_on;            // inside the text columns / rows
  reg [1:0] tx3, ty3;
  reg [2:0] tgx, tch, tgy;
  reg adv, pic_end;            // counters move now (1 clk after a pixel accept); after the last pixel
  reg xs_wrap, x_last, tx_start, tx3_wrap, tgx_wrap, tch_last;
  reg ys_wrap, yb_wrap, y_last, ty_start, ty3_wrap, tgy_last;
  always @(posedge clk) begin
    xs_wrap  <= xs10 == XS_LAST;
    x_last   <= xs10 == XS_LAST && xstep == XSTEP_LAST;
    tx_start <= xstep == 5'd0 && xs10 == TEXT_X - 1'b1;
    tx3_wrap <= tx3 == SCALE_LAST;
    tgx_wrap <= tgx == ADV_LAST;
    tch_last <= tch == CHARS_LAST;
    ys_wrap  <= ys20 == YS_LAST;
    yb_wrap  <= yblk == YBLK_LAST;
    y_last   <= ys20 == YS_LAST && yblk == YBLK_LAST;
    ty_start <= yblk == 4'd0 && ys20 == TEXT_Y - 1'b1;
    ty3_wrap <= ty3 == SCALE_LAST;
    tgy_last <= tgy == GLYPH_H_LAST;
  end
  always @(posedge clk)
    if (rst) begin
      {xs10, xstep, ys20, yblk} <= '0;
      {tx_on, ty_on, tx3, ty3, tgx, tch, tgy} <= '0;
    end else if (adv) begin
      xs10 <= xs_wrap ? 4'd0 : xs10 + 1'b1;
      if (xs_wrap) xstep <= xstep + 1'b1;
      if (tx_start) begin
        tx_on <= 1'b1; tx3 <= '0; tgx <= '0; tch <= '0;
      end else if (tx_on) begin
        tx3 <= tx3_wrap ? 2'd0 : tx3 + 1'b1;
        if (tx3_wrap) begin
          tgx <= tgx_wrap ? 3'd0 : tgx + 1'b1;
          if (tgx_wrap) begin
            tch <= tch + 1'b1;
            if (tch_last) tx_on <= 1'b0;
          end
        end
      end
      if (x_last) begin
        ys20 <= ys_wrap ? 5'd0 : ys20 + 1'b1;
        if (ys_wrap) yblk <= yb_wrap ? 4'd0 : yblk + 1'b1;
        if (ty_start) begin
          ty_on <= 1'b1; ty3 <= '0; tgy <= '0;
        end else if (ty_on) begin
          ty3 <= ty3_wrap ? 2'd0 : ty3 + 1'b1;
          if (ty3_wrap) begin
            tgy <= tgy + 1'b1;
            if (tgy_last) ty_on <= 1'b0;
          end
        end
      end
    end

  // ---------------- pixel index: 3 register stages
  reg [4:0] glyph;
  always @* begin
    case ({tch, tgy})        // "TOP LEFT", rows top to bottom, MSB = left column
      6'o00, 6'o70: glyph = 5'h1F;  6'o01, 6'o02, 6'o03, 6'o04, 6'o05, 6'o06, 6'o71, 6'o72, 6'o73, 6'o74, 6'o75, 6'o76: glyph = 5'h04;  // T
      6'o10, 6'o16: glyph = 5'h0E;  6'o11, 6'o12, 6'o13, 6'o14, 6'o15: glyph = 5'h11;                                                  // O
      6'o20, 6'o23: glyph = 5'h1E;  6'o21, 6'o22: glyph = 5'h11;  6'o24, 6'o25, 6'o26: glyph = 5'h10;                                // P
      6'o40, 6'o41, 6'o42, 6'o43, 6'o44, 6'o45: glyph = 5'h10;  6'o46: glyph = 5'h1F;                                                 // L
      6'o50, 6'o56: glyph = 5'h1F;  6'o53: glyph = 5'h1E;  6'o51, 6'o52, 6'o54, 6'o55: glyph = 5'h10;                                // E
      6'o60: glyph = 5'h1F;  6'o63: glyph = 5'h1E;  6'o61, 6'o62, 6'o64, 6'o65, 6'o66: glyph = 5'h10;                                 // F
      default: glyph = 5'h00;                                                                                                         // space
    endcase
  end
  reg [GLYPH_W-1:0] glyph_l;   // index = column from the left
  reg [2:0] ramp;              // channels of this ramp row (red, green, blue, grey)
  reg text_on, xb, yb, hdr, bars, box_y, box_x, frbit;   // stage 1
  reg border, text, box;                                 // stage 2
  integer gb;
  always @(posedge clk) begin
    for (gb = 0; gb < GLYPH_W; gb++) glyph_l[gb] <= glyph[GLYPH_W - 1 - gb];
    case (yblk[1:0])
      2'd0: ramp <= M_R;
      2'd1: ramp <= M_G;
      2'd2: ramp <= M_B;
      default: ramp <= M_W;
    endcase
    text_on <= tx_on && ty_on && tgx != ADV_LAST;
    xb      <= (xstep == 5'd0 && below(xs10, BORDER)) || (xstep == XSTEP_LAST && !below(xs10, BORDER_X_HI));
    yb      <= (yblk == 4'd0 && below(ys20, BORDER_Y)) || (yblk == YBLK_LAST && !below(ys20, BORDER_Y_HI));
    hdr     <= below(yblk, YBLK_BARS);
    bars    <= below(yblk, YBLK_RAMPS);
    box_y   <= (yblk == 4'd0 && !below(ys20, BOX_Y0)) || (yblk == 4'd1 && below(ys20, BOX_Y1_NEXT));
    box_x   <= xstep[4] && !xstep[0];
    frbit   <= fr[~xstep[3:1]];
    border  <= xb || yb;
    text    <= text_on && glyph_l[tgx];
    box     <= box_y && box_x && frbit;
    // bar b (xstep / 4) = white, yellow, cyan, green, magenta, red, blue, black: R = ~b1, G = ~b2, B = ~b0
    // clear frame: black
    px_data <= !cleared ? IDX_BLACK : border ? IDX_WHITE : hdr ? (text ? IDX_WHITE : box ? IDX_GREEN : IDX_BLACK) :
               bars ? {~xstep[3], ~xstep[4], ~xstep[2], LVL_FULL} : {ramp, xstep};
  end

  // ---------------- CRC-16/CCITT (0x1021, init FFFF, MSB first) of {D/C, SDO} at each SCK rise
  localparam [15:0] CRC_POLY = 16'h1021, CRC_INIT = 16'hFFFF;
  function automatic [15:0] crc_bit(input [15:0] c, input b);
    crc_bit = {c[14:0], 1'b0} ^ ((c[15] ^ b) ? CRC_POLY : 16'h0000);
  endfunction
  reg [15:0] crc;
  reg sck_q, crc_clr;
  always @(posedge clk) begin
    sck_q <= lcd_sck;
    if (rst || crc_clr) crc <= CRC_INIT;
    else if (lcd_sck && !sck_q) crc <= crc_bit(crc_bit(crc, lcd_dc), lcd_sdo);
  end

  // ---------------- report over the UART (8N1): A4 + kind (0 init + clear, 1 frame), frame, crc lo, crc hi, 5A
  localparam [7:0] MAGIC = 8'hA4, TRAIL = 8'h5A;
  localparam [2:0] REP_LAST = 3'd4, RB_IDLE = 3'd7;        // RB_IDLE + 1 = first byte
  localparam BCW = $clog2(BAUD_DIV);
  localparam [BCW-1:0] BC_LAST = BAUD_DIV - 1;
  localparam [3:0] UBIT_LAST = 4'd9;                     // start, 8 data, stop
  localparam FRAME_BITS = 10;
  reg [BCW+3:0] ut;                                      // {bit, clk in bit}
  reg [2:0] rb;                                          // byte on the line
  reg [7:0] rep_n;                                       // next byte
  reg [FRAME_BITS-1:0] ush;
  reg bit_end, byte_end, rb_last, tx_done;               // ut at the last clk of a bit / of the stop bit / report
  always @(posedge clk) begin
    case (rb + 1'b1)
      3'd0: rep_n <= MAGIC | {7'd0, cleared};
      3'd1: rep_n <= fr;
      3'd2: rep_n <= crc[7:0];
      3'd3: rep_n <= crc[15:8];
      default: rep_n <= TRAIL;
    endcase
    bit_end  <= ut[BCW-1:0] == BC_LAST - 1'b1;
    byte_end <= ut == {UBIT_LAST, BC_LAST} - 1'b1;
    rb_last  <= rb == REP_LAST;
    tx_done  <= s_tx && rb_last && ut == {UBIT_LAST, BC_LAST} - 1'b1;
  end
  assign uart_tx = ush[0];

  // ---------------- sequencer
  wire pal_end = s_pal && pal_ready && k_last;
  wire win_go  = s_win && win_ready;
  wire px_hs   = s_px && px_ready;
  wire go_tx   = s_drain && idle;
  always @(posedge clk) begin
    crc_clr <= tx_done;
    adv     <= px_hs;
    pic_end <= px_hs && x_last && y_last;
    k_last  <= &k;
    if (rst) begin
      {s_pal, s_win, s_px, s_drain, s_tx} <= 5'b10000;
      k <= '0; cleared <= 1'b0; fr <= '0;
      ut <= '0; rb <= RB_IDLE; ush <= '1; adv <= 1'b0; pic_end <= 1'b0;
    end else begin
      s_pal   <= s_pal && !pal_end;
      s_win   <= (s_win && !win_go) || pal_end || tx_done;
      s_px    <= (s_px && !pic_end) || win_go;
      s_drain <= (s_drain && !go_tx) || (s_px && pic_end);
      s_tx    <= (s_tx && !tx_done) || go_tx;
      if (s_pal && pal_ready) k <= k + 1'b1;
      if (s_tx) ut <= ut + 1'b1;
      if (s_tx && byte_end) ut <= '0;
      if (go_tx) begin ush <= {1'b1, rep_n, 1'b0}; rb <= rb + 1'b1; end
      else if (s_tx && byte_end) begin
        if (rb_last) rb <= RB_IDLE;
        else begin ush <= {1'b1, rep_n, 1'b0}; rb <= rb + 1'b1; end
      end else if (s_tx && bit_end) ush <= {1'b1, ush[FRAME_BITS-1:1]};
      if (tx_done) begin
        cleared <= 1'b1;
        if (cleared) fr <= fr + 1'b1;
      end
    end
  end
endmodule
