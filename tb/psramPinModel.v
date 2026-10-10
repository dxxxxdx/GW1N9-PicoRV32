`timescale 1ns / 1ps
`default_nettype none

// Small pin-level HyperBus model for the on-package x8 die. It consumes the
// six CA bytes on CK edges, accepts the same fixed-2x-latency CR0 write as the
// proven single-word controller, and drives DQ/RWDS for subsequent reads.
// This tests the PHY IOB DDR ports; it is not a transistor/timing model.
module psramPinModel #(
    parameter integer DIE = 0,
    parameter integer WORDS = 8192
) (
    input  wire ck,
    input  wire cs_n,
    input  wire reset_n,
    inout  wire [7:0] dq,
    inout  wire rwds,
    output reg [15:0] cr0,
    output reg [31:0] command_count,
    output reg [31:0] read_count,
    output reg [31:0] write_count
);
    reg [15:0] memory [0:WORDS-1];
    reg [47:0] ca;
    reg [21:0] byte_addr;
    reg is_read;
    reg is_register;
    reg dq_drive;
    reg rwds_drive;
    reg [7:0] dq_value;
    reg rwds_value;
    integer edge_index;
    integer word_index;
    integer i;

    assign dq = dq_drive ? dq_value : 8'hzz;
    assign rwds = rwds_drive ? rwds_value : 1'bz;

    initial begin
        cr0 = 16'hffff;
        command_count = 0;
        read_count = 0;
        write_count = 0;
        ca = 48'd0;
        byte_addr = 22'd0;
        is_read = 1'b0;
        is_register = 1'b0;
        dq_drive = 1'b0;
        rwds_drive = 1'b0;
        dq_value = 8'd0;
        rwds_value = 1'b1;
        edge_index = 0;
        for (i = 0; i < WORDS; i = i + 1)
            memory[i] = 16'hffff;
    end

    always @(posedge cs_n or negedge reset_n) begin
        edge_index = 0;
        ca = 48'd0;
        dq_drive = 1'b0;
        rwds_drive = 1'b0;
    end

    // CK leads the FPGA fabric sampling clock. The 100 ps offset observes
    // the vendor ODDR outputs after their delta-cycle update, then changes
    // read DQ/RWDS in time for the following fabric IDDR sample.
    always @(posedge ck or negedge ck) begin
        #0.1;
        if (reset_n && !cs_n) begin
            if ($test$plusargs("TRACE_PS") && DIE == 0 &&
                edge_index < 25)
                $display("MODEL EDGE t=%0t edge=%0d ck=%b dq=%h rwds=%b ca=%h",
                         $time, edge_index, ck, dq, rwds, ca);
            if (edge_index < 6) begin
                if (dq === 8'hzz)
                    $fatal(1, "die%0d CA edge%0d is undriven", DIE, edge_index);
                ca = {ca[39:0], dq};
                if (edge_index == 5) begin
                    command_count = command_count + 1;
                    is_read = ca[47];
                    is_register = ca[46];
                    byte_addr = {ca[33:16], ca[2:0], 1'b0};
                    if (ca[45] !== 1'b1)
                        $fatal(1, "die%0d non-linear CA %h", DIE, ca);
                    if (is_register && ca[47:0] != 48'h60_00_01_00_00_00 &&
                        ca[47:0] != 48'he0_00_01_00_00_00)
                        $fatal(1, "die%0d unexpected register CA %h", DIE, ca);
                    if (!is_register && byte_addr[21:1] >= WORDS)
                        $fatal(1, "die%0d test address outside model %h", DIE, byte_addr);
                    if (is_read)
                        read_count = read_count + 1;
                    else
                        write_count = write_count + 1;
                end
            end else if (!is_read && is_register && edge_index == 6) begin
                cr0[15:8] = dq;
            end else if (!is_read && is_register && edge_index == 7) begin
                cr0[7:0] = dq;
                $display("MODEL die%0d CR0=%h", DIE, cr0);
            end else if (!is_read && !is_register && edge_index >= 16) begin
                word_index = (byte_addr >> 1) + ((edge_index - 16) >> 1);
                if ($test$plusargs("TRACE_PS") && DIE == 0 &&
                    edge_index < 24)
                    $display("MODEL WRITE t=%0t edge=%0d word=%0d dq=%h rwds=%b",
                             $time, edge_index, word_index, dq, rwds);
                if (word_index < WORDS && rwds === 1'b0) begin
                    if (((edge_index - 16) & 1) == 0)
                        memory[word_index][15:8] = dq;
                    else
                        memory[word_index][7:0] = dq;
                end
            end

            if (is_read && edge_index >= 16) begin
                word_index = (byte_addr >> 1) + ((edge_index - 16) >> 1);
                if (is_register || word_index < WORDS) begin
                    // CK lags the fabric clock. At the IDDR outputs Q0 is
                    // the byte launched on CK's falling edge, Q1 the byte
                    // launched on its preceding rising edge. Put the low
                    // byte on the rising edge and the high byte on falling.
                    dq_value = is_register ?
                        (((edge_index - 16) & 1) == 0 ? cr0[7:0] : cr0[15:8]) :
                        (((edge_index - 16) & 1) == 0 ?
                         memory[word_index][7:0] : memory[word_index][15:8]);
                    dq_drive = 1'b1;
                    rwds_value = ((edge_index - 16) & 1) == 0;
                    rwds_drive = 1'b1;
                    if ($test$plusargs("TRACE_PS") && DIE == 0 &&
                        edge_index < 24)
                        $display("MODEL READ t=%0t edge=%0d word=%0d dq=%h rwds=%b",
                                 $time, edge_index, word_index,
                                 dq_value, rwds_value);
                end
            end
            edge_index = edge_index + 1;
        end
    end
endmodule

`default_nettype wire
