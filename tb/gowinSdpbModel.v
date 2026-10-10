`timescale 1ns / 1ps

// Logical dual-clock SDPB shell shared by HDMI FIFO and font-memory tests.
// ADA[1:0] are byte enables in 16-bit mode; address bits live in [13:4].
module SDPB #(
    parameter READ_MODE = 1'b0,
    parameter BIT_WIDTH_0 = 32,
    parameter BIT_WIDTH_1 = 32,
    parameter [2:0] BLK_SEL_0 = 3'b000,
    parameter [2:0] BLK_SEL_1 = 3'b000,
    parameter RESET_MODE = "SYNC"
) (
    output reg [31:0] DO,
    input wire [31:0] DI,
    input wire [2:0] BLKSELA, BLKSELB,
    input wire [13:0] ADA, ADB,
    input wire CLKA, CLKB, CEA, CEB, OCE, RESETA, RESETB
);
    reg [15:0] memory [0:1023];
    always @(posedge CLKA) begin
        if (CEA && BLKSELA == BLK_SEL_0) begin
            if (ADA[0]) memory[ADA[13:4]][7:0] <= DI[7:0];
            if (ADA[1]) memory[ADA[13:4]][15:8] <= DI[15:8];
        end
    end
    always @(posedge CLKB) begin
        if (RESETB)
            DO <= 32'd0;
        else if (CEB && OCE && BLKSELB == BLK_SEL_1)
            DO <= {16'd0, memory[ADB[13:4]]};
    end
    wire unused = READ_MODE ^ RESETA ^ (BIT_WIDTH_0 == BIT_WIDTH_1) ^
                  (RESET_MODE == "SYNC");
endmodule
