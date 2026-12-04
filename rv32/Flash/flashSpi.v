`timescale 1ns / 1ps
`default_nettype none

// Mode-0 single-bit SPI. Each descriptor owns CS for its complete transaction.
// Address and payload lengths are latched; write payload is backpressured.
module flashSpi #(
    parameter integer HALF_PERIOD = 2
) (
    input wire clk, reset_n,
    input wire start,
    input wire [7:0] opcode,
    input wire has_address,
    input wire [23:0] address,
    input wire [12:0] read_length,
    input wire [8:0] write_length,
    output wire busy,
    output reg done,
    input wire [7:0] tx_data,
    input wire tx_valid,
    output wire tx_ready,
    output reg [7:0] rx_data,
    output reg rx_valid,
    output reg spi_cs_n, spi_clk, spi_mosi,
    input wire spi_miso
);
    localparam IDLE=0, HEADER=1, READ=2, WRITE=3;
    reg [1:0] state;
    reg [2:0] header_index, header_last;
    reg [31:0] header;
    reg [12:0] read_left;
    reg [8:0] write_left;
    reg [2:0] cooldown;
    reg shifting;
    reg [3:0] bit_count;
    function integer divider_width;
        input integer maximum;
        begin divider_width=0;
            while(maximum>0) begin divider_width=divider_width+1; maximum=maximum>>1; end
            if(divider_width==0) divider_width=1;
        end
    endfunction
    reg [divider_width(HALF_PERIOD-1)-1:0] divider;
    reg [7:0] shift_tx, shift_rx;
    assign busy = state != IDLE || cooldown != 0;
    assign tx_ready = state == WRITE && !shifting;
    wire launch = !shifting &&
                  (state == HEADER || state == READ ||
                   (state == WRITE && tx_valid));
    wire [7:0] launch_data = state == HEADER ? header[31:24] :
                             state == WRITE ? tx_data : 8'hff;

    always @(posedge clk) begin
        done <= 0;
        rx_valid <= 0;
        if (!reset_n) begin
            state <= IDLE; cooldown <= 3; shifting <= 0;
            spi_cs_n <= 1; spi_clk <= 0; spi_mosi <= 0;
            header_index <= 0; header_last <= 0; header <= 0;
            read_left <= 0; write_left <= 0;
            divider <= 0; bit_count <= 0; shift_tx <= 0; shift_rx <= 0;
            rx_data <= 0;
        end else begin
            if (cooldown != 0) cooldown <= cooldown - 1'b1;
            if (state == IDLE && cooldown == 0 && start) begin
                spi_cs_n <= 0;
                header <= {opcode, address};
                header_index <= 0;
                header_last <= has_address ? 3 : 0;
                read_left <= read_length;
                write_left <= write_length;
                state <= HEADER;
            end
            if (launch) begin
                shifting <= 1;
                shift_tx <= launch_data;
                spi_mosi <= launch_data[7];
                shift_rx <= 0;
                bit_count <= 0;
                divider <= HALF_PERIOD - 1;
            end else if (shifting) begin
                if (divider != 0) divider <= divider - 1'b1;
                else begin
                    divider <= HALF_PERIOD - 1;
                    if (!spi_clk) begin
                        spi_clk <= 1;
                        shift_rx <= {shift_rx[6:0], spi_miso};
                    end else begin
                        spi_clk <= 0;
                        shift_tx <= {shift_tx[6:0], 1'b0};
                        spi_mosi <= shift_tx[6];
                        if (bit_count == 7) begin
                            shifting <= 0;
                            if (state == HEADER) begin
                                if (header_index != header_last) begin
                                    header <= {header[23:0], 8'd0};
                                    header_index <= header_index + 1'b1;
                                end else if (read_left != 0) state <= READ;
                                else if (write_left != 0) state <= WRITE;
                                else begin
                                    state <= IDLE; spi_cs_n <= 1;
                                    cooldown <= 3; done <= 1;
                                end
                            end else if (state == READ) begin
                                rx_data <= shift_rx; rx_valid <= 1;
                                read_left <= read_left - 1'b1;
                                if (read_left == 1) begin
                                    state <= IDLE; spi_cs_n <= 1;
                                    cooldown <= 3; done <= 1;
                                end
                            end else begin
                                write_left <= write_left - 1'b1;
                                if (write_left == 1) begin
                                    state <= IDLE; spi_cs_n <= 1;
                                    cooldown <= 3; done <= 1;
                                end
                            end
                        end else bit_count <= bit_count + 1'b1;
                    end
                end
            end
        end
    end
endmodule
`default_nettype wire
