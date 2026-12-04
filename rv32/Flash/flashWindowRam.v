`timescale 1ns / 1ps
`default_nettype none

// Exactly two 18-Kbit blocks. Each 9-bit physical lane is {execute, byte}.
// Writes always replace a complete 18-bit entry. The controller merges partial
// CPU writes first, so adjacent bytes never depend on a changing BSRAM byte mask.
module flashWindowRam (
    input wire clk,
    input wire write_enable, write_bank,
    input wire [9:0] write_index,
    input wire [15:0] write_data,
    input wire [1:0] write_execute,
    input wire read_enable, read_bank,
    input wire [9:0] read_index,
    output wire [15:0] read_data,
    output wire [1:0] read_execute
);
    wire [35:0] data [0:1];
    wire [17:0] packed_write = {write_execute[1], write_data[15:8],
                                write_execute[0], write_data[7:0]};
    reg selected_bank;
    always @(posedge clk) if (read_enable) selected_bank <= read_bank;
    wire [17:0] packed_read = selected_bank ? data[1][17:0] : data[0][17:0];
    assign read_data = {packed_read[16:9], packed_read[7:0]};
    assign read_execute = {packed_read[17], packed_read[8]};
    genvar bank;
    generate for (bank=0; bank<2; bank=bank+1) begin: windows
        SDPX9B ram (
            .DO(data[bank]), .DI({18'd0, packed_write}),
            .BLKSELA(3'b000), .BLKSELB(3'b000),
            .ADA({write_index, 2'b00, 2'b11}),
            .ADB({read_index, 4'b0000}),
            .CLKA(clk), .CLKB(clk),
            .CEA(write_enable && write_bank == bank),
            .CEB(read_enable && read_bank == bank), .OCE(1'b1),
            .RESETA(1'b0), .RESETB(1'b0)
        );
        defparam ram.READ_MODE = 1'b0;
        defparam ram.BIT_WIDTH_0 = 18;
        defparam ram.BIT_WIDTH_1 = 18;
        defparam ram.BLK_SEL_0 = 3'b000;
        defparam ram.BLK_SEL_1 = 3'b000;
        defparam ram.RESET_MODE = "SYNC";
    end endgenerate
endmodule
`default_nettype wire
