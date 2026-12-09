// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// tb_ili9341_rtl: the example top with short LCD waits; decodes the status UART and prints one line per report
// ("REPORT kind frame crc clk"); check_sim.py compares them with board/ili9341_rtl_crc.py. Checks here: LCD reset
// pulse, CS# low, RP2040 mirrors = LCD pins, UART framing.
`timescale 1ns/1ps
`default_nettype none
module Global_Clock (output wire CLK);
  assign CLK = tb.clk;
endmodule

module tb;
  parameter WAIT_CYC = 1024;                // > palette load: same order of events as on the board
  parameter REPORTS = 3;                    // init + clear, then frames
  localparam HALF = 5;                      // ns
  localparam RST_CLKS = 20, BAUD_DIV = 16, BYTE_BITS = 8, REPORT_BYTES = 5;
  localparam TIMEOUT_CLKS = 64'd20_000_000;
  reg clk = 1'b0, rst_n = 1'b0;
  always #HALF clk = ~clk;
  reg [63:0] cyc = 0;
  always @(posedge clk) cyc <= cyc + 1;

  wire sck, sdo, dc, cs_n, lrst_n, m_sck, m_sdo, m_cs, tx;
  ili9341_rtl #(.WAIT_CYC(WAIT_CYC)) dut (
    .lcd_sck(sck), .lcd_sdo(sdo), .lcd_dc(dc), .lcd_cs_n(cs_n), .lcd_rst_n(lrst_n), .rp_gp10(rst_n),
    .rp_gp11(m_sck), .rp_gp12(m_sdo), .rp_gp13(m_cs), .rp_gp9(tx));

  integer errors = 0, ubytes = 0, i;
  reg [BYTE_BITS-1:0] ub;
  reg [BYTE_BITS-1:0] rep [0:REPORT_BYTES-1];
  reg seen_rst_low = 0;
  always @(posedge clk) begin
    if ({m_sck, m_sdo, m_cs} !== {sck, sdo, cs_n}) begin errors++; $display("FAIL mirror"); end
    if (rst_n && lrst_n === 1'b0) seen_rst_low <= 1'b1;
  end
  always @(posedge sck) if (cs_n !== 1'b0 || lrst_n !== 1'b1) begin
    errors++; $display("FAIL SCK rise with CS# %b, LCD reset %b", cs_n, lrst_n);
  end

  // UART 8N1 at clk / BAUD_DIV
  initial begin
    @(posedge rst_n);
    forever begin
      @(negedge tx);
      repeat (BAUD_DIV / 2) @(posedge clk);
      if (tx !== 1'b0) begin errors++; $display("FAIL UART start bit"); end
      for (i = 0; i < BYTE_BITS; i++) begin
        repeat (BAUD_DIV) @(posedge clk);
        ub[i] = tx;
      end
      repeat (BAUD_DIV) @(posedge clk);
      if (tx !== 1'b1) begin errors++; $display("FAIL UART stop bit"); end
      rep[ubytes % REPORT_BYTES] = ub;
      ubytes++;
      if (ubytes % REPORT_BYTES == 0)
        $display("REPORT %0d %0d %04x %0d", rep[0][0], rep[1], {rep[3], rep[2]}, cyc - RST_CLKS);
    end
  end

  initial begin
    repeat (RST_CLKS) @(posedge clk);
    if (lrst_n !== 1'b0 || tx !== 1'b1) begin errors++; $display("FAIL in reset: LCD reset %b, UART %b", lrst_n, tx); end
    rst_n = 1'b1;
    fork
      wait (ubytes >= REPORTS * REPORT_BYTES);
      begin
        while (cyc < TIMEOUT_CLKS) @(posedge clk);
        errors++; $display("FAIL timeout");
      end
    join_any
    if (!seen_rst_low) begin errors++; $display("FAIL no LCD reset pulse"); end
    $display("WAIT_CYC %0d", WAIT_CYC);
    if (errors) $display("TB FAIL (%0d)", errors); else $display("TB PASS");
    $finish;
  end
endmodule
