`timescale 1ns / 1ps
`default_nettype none

// Minimal logical IOB/BSRAM shells for source-level transaction tests. These
// preserve DDR byte ordering and one-cycle block-RAM reads, but make no claim
// about Gowin placement, clock insertion delay, or on-package timing.
module GSR (input wire GSRI);
    wire unused = GSRI;
endmodule

module ODDR (
    input wire CLK, D0, D1, TX,
    output wire Q0, Q1
);
    reg rise_data = 1'b0;
    reg fall_data = 1'b0;
    reg tristate = 1'b1;
    always @(posedge CLK) begin
        rise_data <= D0;
        fall_data <= D1;
        tristate <= TX;
    end
    assign Q0 = CLK ? rise_data : fall_data;
    assign Q1 = tristate;
endmodule

module IDDR (
    input wire CLK, D,
    output reg Q0 = 1'b0,
    output reg Q1 = 1'b0
);
    reg fall_sample = 1'b0;
    always @(negedge CLK)
        fall_sample <= D;
    always @(posedge CLK) begin
        Q0 <= D;
        Q1 <= fall_sample;
    end
endmodule

module SDPX9B #(
    parameter READ_MODE = 1'b0,
    parameter BIT_WIDTH_0 = 18,
    parameter BIT_WIDTH_1 = 18,
    parameter [2:0] BLK_SEL_0 = 3'b000,
    parameter [2:0] BLK_SEL_1 = 3'b000,
    parameter RESET_MODE = "SYNC"
) (
    output wire [35:0] DO,
    input wire [35:0] DI,
    input wire [2:0] BLKSELA, BLKSELB,
    input wire [13:0] ADA, ADB,
    input wire CLKA, CLKB, CEA, CEB, OCE, RESETA, RESETB
);
    reg [17:0] memory [0:1023];
    reg [17:0] read_data = 18'd0;
    assign DO = {18'd0, read_data};
    always @(posedge CLKA)
        if (CEA && !RESETA)
            memory[ADA[13:4]] <= DI[17:0];
    always @(posedge CLKB)
        if (RESETB)
            read_data <= 18'd0;
        else if (CEB && OCE)
            read_data <= memory[ADB[13:4]];
    wire unused = &{1'b0, BLKSELA, BLKSELB, ADA[3:0], ADB[3:0],
                    READ_MODE, BIT_WIDTH_0[0], BIT_WIDTH_1[0],
                    BLK_SEL_0, BLK_SEL_1};
endmodule

`default_nettype wire
