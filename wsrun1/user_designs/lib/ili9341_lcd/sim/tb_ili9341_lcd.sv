// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// tb_ili9341_lcd: SPI decoder (mode 0) checks every LCD byte against a queue of expected {D/C, byte}: init order,
// wait lengths, window commands, pixels (PAL = 0: RGB565, PAL = 1: through the palette), raw bytes. Random valid gaps,
// a full-rate burst (32 clk per pixel), a window while pixels are in flight, a palette rewrite.
//   iverilog -g2012 -P tb.PAL=1 -o tb.vvp tb_ili9341_lcd.sv gf_sram_512x8.v ../ili9341_lcd.sv && vvp -n tb.vvp
`timescale 1ns/1ps
`default_nettype none
module tb;
  parameter PAL = 1;
  parameter WAIT_CYC = 64;
  localparam HALF = 5;                                  // ns
  localparam WW = $clog2(WAIT_CYC), LONG = 1 << WW, SHORT = LONG >> 4;
  localparam DC_CMD = 1'b0, DC_DATA = 1'b1;
  localparam RST_CLKS = 5, TIMEOUT_CLKS = 200_000;
  localparam BURST_CLK_PER_PX = 32;
  localparam N_PAL = 256;
  localparam MAX_GAP = 3;
  localparam N_WIN_BYTES = 10;                          // CASET + 4, PASET + 4 (RAMWR in flight when px_ready)

  reg clk = 1'b0, rst = 1'b1;
  always #HALF clk = ~clk;
  reg [63:0] cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  reg  [8:0]  x0 = 0, y0 = 0, x1 = 0, y1 = 0;
  reg         win_stb = 0, px_valid = 0, pal_we = 0, cmd_valid = 0, cmd_dc = 0;
  reg  [15:0] px_data = 0, pal_rgb565 = 0;
  reg  [7:0]  pal_idx = 0, cmd_byte = 0;
  wire        init_done, idle, win_ready, px_ready, pal_ready, cmd_ready;
  wire        sck, sdo, dc, cs_n, lrst_n;
  ili9341_lcd #(.WAIT_CYC(WAIT_CYC), .PAL(PAL)) dut (
    .clk(clk), .rst(rst), .init_done(init_done), .idle(idle),
    .x0(x0), .y0(y0), .x1(x1), .y1(y1), .win_stb(win_stb), .win_ready(win_ready),
    .px_valid(px_valid), .px_data(px_data), .px_ready(px_ready),
    .pal_we(pal_we), .pal_idx(pal_idx), .pal_rgb565(pal_rgb565), .pal_ready(pal_ready),
    .cmd_valid(cmd_valid), .cmd_dc(cmd_dc), .cmd_byte(cmd_byte), .cmd_ready(cmd_ready),
    .lcd_sck(sck), .lcd_sdo(sdo), .lcd_dc(dc), .lcd_cs_n(cs_n), .lcd_rst_n(lrst_n));

  integer errors = 0;
  task automatic fail(input string s);
    errors++;
    $display("FAIL @%0d: %s", cyc, s);
  endtask

  // ---------------- expected bytes, SPI decoder
  reg [8:0] exp_q[$];
  reg [15:0] pal[0:N_PAL-1];
  integer nbit = 0, nbytes = 0, win_bytes = 0;
  reg [7:0] sh;
  reg [63:0] b_first [0:4095];                          // clk of the first SCK rise per byte
  reg [63:0] b_last  [0:4095];
  reg [8:0] got, want;
  task automatic expect_byte(input d, input [7:0] b);
    exp_q.push_back({d, b});
  endtask
  task automatic expect_px(input [15:0] v);
    reg [15:0] c;
    c = PAL ? pal[v[7:0]] : v;
    expect_byte(DC_DATA, c[15:8]);
    expect_byte(DC_DATA, c[7:0]);
  endtask
  always @(posedge sck) begin
    if (cs_n !== 1'b0) fail("SCK rise with CS# high");
    if (nbit == 0) b_first[nbytes] = cyc;
    sh = {sh[6:0], sdo};
    nbit++;
    if (nbit == 8) begin
      b_last[nbytes] = cyc;
      got = {dc, sh};
      if (exp_q.size() == 0) fail($sformatf("byte %0d: unexpected %b %02x", nbytes, dc, sh));
      else begin
        want = exp_q.pop_front();
        if (got !== want) fail($sformatf("byte %0d: got %b %02x, want %b %02x", nbytes, got[8], got[7:0],
                                         want[8], want[7:0]));
      end
      nbit = 0; nbytes++; win_bytes++;
    end
  end

  // ---------------- LCD reset pulse, no handshakes before init
  reg [63:0] t_rst_fall = 0, t_rst_rise = 0;
  always @(negedge lrst_n) t_rst_fall = cyc;
  always @(posedge lrst_n) t_rst_rise = cyc;
  reg win_open = 0;
  always @(negedge clk) begin
    if (!init_done && (win_ready || px_ready || cmd_ready)) fail("ready before init_done");
    if (win_open && px_ready) begin
      if (win_bytes < N_WIN_BYTES) fail($sformatf("px_ready after %0d window bytes", win_bytes));
      win_open = 0;
    end
    if (PAL == 0 && pal_ready) fail("pal_ready with PAL = 0");
  end

  // ---------------- drivers (change on negedge; handshake at the next posedge with valid & ready)
  task automatic gap(input integer max);
    repeat ($urandom % (max + 1)) @(negedge clk);
  endtask
  task automatic pal_write(input [7:0] k, input [15:0] v);
    @(negedge clk);
    pal_we = 1; pal_idx = k; pal_rgb565 = v;
    #1 while (!pal_ready) begin @(negedge clk); #1; end
    pal[k] = v;
    @(negedge clk);
    pal_we = 0; pal_idx = 8'hxx; pal_rgb565 = 16'hxxxx;
  endtask
  task automatic window(input [8:0] a0, input [8:0] b0, input [8:0] a1, input [8:0] b1);
    @(negedge clk);
    x0 = a0; y0 = b0; x1 = a1; y1 = b1; win_stb = 1;
    #1 while (!win_ready) begin @(negedge clk); #1; end
    win_bytes = -exp_q.size();                         // pixel bytes still ahead of the window
    win_open = 1;
    expect_byte(DC_CMD, 8'h2A);
    expect_byte(DC_DATA, {7'd0, a0[8]}); expect_byte(DC_DATA, a0[7:0]);
    expect_byte(DC_DATA, {7'd0, a1[8]}); expect_byte(DC_DATA, a1[7:0]);
    expect_byte(DC_CMD, 8'h2B);
    expect_byte(DC_DATA, {7'd0, b0[8]}); expect_byte(DC_DATA, b0[7:0]);
    expect_byte(DC_DATA, {7'd0, b1[8]}); expect_byte(DC_DATA, b1[7:0]);
    expect_byte(DC_CMD, 8'h2C);
    @(negedge clk);
    win_stb = 0;
  endtask
  task automatic pixel(input [15:0] v, input integer max_gap);
    gap(max_gap);
    if (!px_valid) @(negedge clk);
    px_valid = 1; px_data = v;
    #1 while (!px_ready) begin @(negedge clk); #1; end
    expect_px(v);
    @(posedge clk);
    if (max_gap > 0) begin @(negedge clk); px_valid = 0; px_data = 16'hxxxx; end
    else #1 ;
  endtask
  task automatic raw(input d, input [7:0] b);
    @(negedge clk);
    cmd_valid = 1; cmd_dc = d; cmd_byte = b;
    #1 while (!cmd_ready) begin @(negedge clk); #1; end
    expect_byte(d, b);
    @(negedge clk);
    cmd_valid = 0;
  endtask

  // ---------------- test
  integer i, n0, n1;
  integer burst_first, burst_n;
  initial begin
    // init bytes
    expect_byte(DC_CMD, 8'h01); expect_byte(DC_CMD, 8'h11);
    expect_byte(DC_CMD, 8'h36); expect_byte(DC_DATA, 8'h28);
    expect_byte(DC_CMD, 8'h3A); expect_byte(DC_DATA, 8'h55);
    expect_byte(DC_CMD, 8'h29);
    for (i = 0; i < N_PAL; i++) pal[i] = 16'hxxxx;
    repeat (RST_CLKS) @(posedge clk);
    if (lrst_n !== 1'b0 || cs_n !== 1'b1) fail("LCD reset / CS# during rst");
    @(negedge clk) rst = 0;
    fork
      if (PAL) for (i = 0; i < N_PAL; i++) begin
        gap(1);
        pal_write(i[7:0], (i * 16'h9E37) ^ 16'h5A5A);
      end
      wait (init_done);
    join
    // init timing: reset pulse >= short wait, then >= short wait to SWRESET, >= long after SWRESET and SLPOUT
    if (t_rst_rise - t_rst_fall < SHORT) fail("LCD reset pulse short");
    if (b_first[0] - t_rst_rise < SHORT) fail("SWRESET too early after reset");
    if (b_first[1] - b_last[0] < LONG) fail("SLPOUT too early after SWRESET");
    if (b_first[2] - b_last[1] < LONG) fail("MADCTL too early after SLPOUT");
    $display("init: reset %0d clk, SWRESET +%0d, SLPOUT +%0d, MADCTL +%0d (short %0d, long %0d)",
             t_rst_rise - t_rst_fall, b_first[0] - t_rst_rise, b_first[1] - b_last[0], b_first[2] - b_last[1],
             SHORT, LONG);

    // window with bit 8 set, pixels with random gaps
    window(9'd5, 9'd2, 9'd300, 9'd257);
    for (i = 0; i < 40; i++) pixel($urandom, MAX_GAP);
    // full-rate burst: valid stays high, bytes must be back to back
    wait (exp_q.size() == 0 && nbit == 0);
    burst_first = nbytes; burst_n = 20;
    for (i = 0; i < burst_n; i++) pixel($urandom, 0);
    // window while the burst's last pixel is still in flight, then raw bytes
    @(negedge clk) px_valid = 0;
    window(9'd0, 9'd0, 9'd319, 9'd239);
    wait (exp_q.size() == 0 && nbit == 0);
    n0 = burst_first; n1 = burst_first + 2 * burst_n - 1;
    if (b_first[n1] - b_first[n0] != (2 * burst_n - 1) * BURST_CLK_PER_PX / 2)
      fail($sformatf("burst: %0d clk for %0d bytes", b_first[n1] - b_first[n0], 2 * burst_n));
    else $display("burst: %0d pixels back to back, %0d clk/pixel", burst_n, BURST_CLK_PER_PX);
    raw(DC_CMD, 8'h13);
    raw(DC_DATA, 8'hA5);
    // palette rewrite, then pixels using it
    if (PAL) begin
      wait (idle);
      pal_write(8'd7, 16'hF00F);
    end
    for (i = 0; i < 10; i++) pixel(i % 2 ? 16'd7 : $urandom, MAX_GAP);
    wait (idle);
    repeat (4) @(posedge clk);
    if (exp_q.size() != 0) fail($sformatf("%0d bytes missing", exp_q.size()));
    if (!idle) fail("not idle at the end");
    $display("PAL=%0d: %0d LCD bytes", PAL, nbytes);
    if (errors) $display("TB FAIL (%0d)", errors); else $display("TB PASS");
    $finish;
  end
  initial begin
    #(TIMEOUT_CLKS * 2 * HALF);
    $display("TB FAIL timeout");
    $finish;
  end
endmodule
