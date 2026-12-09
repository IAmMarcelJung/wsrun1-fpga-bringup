// SPDX-FileCopyrightText: 2026 Marcel Jung
// SPDX-License-Identifier: Apache-2.0
// Sim model of the fabric's GF_SRAM_512x8 (clock = fabric clock, here tb.clk): synchronous, active-low CEN / GWEN /
// WEN; q holds while CEN = 1, undefined after a write.
`default_nettype none
module GF_SRAM_512x8 (
  input wire A0, A1, A2, A3, A4, A5, A6, A7, A8,
  input wire WEN0, WEN1, WEN2, WEN3, WEN4, WEN5, WEN6, WEN7,
  input wire D0, D1, D2, D3, D4, D5, D6, D7,
  input wire GWEN, CEN,
  output wire Q0, Q1, Q2, Q3, Q4, Q5, Q6, Q7);
  localparam DEPTH = 512;
  reg [7:0] mem [0:DEPTH-1];
  reg [7:0] q;
  wire [8:0] a = {A8, A7, A6, A5, A4, A3, A2, A1, A0};
  wire [7:0] d = {D7, D6, D5, D4, D3, D2, D1, D0};
  wire [7:0] wen = {WEN7, WEN6, WEN5, WEN4, WEN3, WEN2, WEN1, WEN0};
  assign {Q7, Q6, Q5, Q4, Q3, Q2, Q1, Q0} = q;
  always @(posedge tb.clk) if (!CEN) begin
    if (!GWEN) begin
      mem[a] <= (mem[a] & wen) | (d & ~wen);
      q <= 8'bx;
    end else q <= mem[a];
  end
endmodule
