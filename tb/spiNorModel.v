`timescale 1ns / 1ps
// Behavioral SPI NOR: enforces WEL, 4-KiB erase, NOR programming and 256-B wrap.
module spiNorModel(input wire cs_n,sck,mosi, output reg miso=1);
    reg [7:0] memory[0:16383];
    reg [7:0] payload[0:255];
    reg [7:0] opcode, input_shift, output_byte;
    reg [23:0] address;
    integer bits, phase, address_bytes, index, payload_count;
    integer erase_count=0, program_count=0, busy_polls=0;
    reg wel=0, force_busy=0, protect=0, block_writes=0;
    integer i;
    initial for(i=0;i<16384;i=i+1) memory[i]=(i ^ (i>>8) ^ 8'ha5);
    function [7:0] read_value;
        input integer n;
        begin
            case(opcode)
                8'h05: read_value={6'd0,wel,(busy_polls!=0 || force_busy)};
                8'h9f: case(n) 0:read_value=8'hef; 1:read_value=8'h40; default:read_value=8'h17; endcase
                default: read_value=memory[(address+n)&16383];
            endcase
        end
    endfunction
    always @(negedge cs_n) begin
        bits=0; phase=0; address_bytes=0; index=0; payload_count=0;
        input_shift=0; opcode=0; address=0; output_byte=8'hff; miso=1;
    end
    always @(posedge sck) if(!cs_n) begin
        input_shift={input_shift[6:0],mosi};
        if(bits==7) begin
            bits=0;
            case(phase)
                0: begin
                    opcode=input_shift;
                    if(opcode==8'h03 || opcode==8'h02 || opcode==8'h20) phase=1;
                    else if(opcode==8'h05 || opcode==8'h9f) begin phase=2; output_byte=read_value(0); end
                    else phase=4;
                end
                1: begin
                    address={address[15:0],input_shift}; address_bytes=address_bytes+1;
                    if(address_bytes==3) begin
                        if(opcode==8'h03) begin phase=2; output_byte=read_value(0); end
                        else if(opcode==8'h02) phase=3;
                        else phase=4;
                    end
                end
                2: begin index=index+1; output_byte=read_value(index); end
                3: begin payload[payload_count & 255]=input_shift; payload_count=payload_count+1; end
                default: begin end
            endcase
        end else bits=bits+1;
    end
    always @(negedge sck) if(!cs_n) miso=phase==2 ? output_byte[7-bits] : 1'b1;
    always @(posedge cs_n) begin
        if(opcode==8'h06 && !protect && busy_polls==0 && !force_busy) wel=1;
        if(opcode==8'h20 && address_bytes==3 && wel && !block_writes) begin
            for(i=0;i<4096;i=i+1) memory[((address & 24'hfff000)+i)&16383]=8'hff;
            wel=0; busy_polls=3; erase_count=erase_count+1;
        end
        if(opcode==8'h02 && payload_count!=0 && wel && !block_writes) begin
            for(i=0;i<payload_count;i=i+1)
                memory[((address & 24'hffff00)+((address+i)&255))&16383]=
                  memory[((address & 24'hffff00)+((address+i)&255))&16383] & payload[i & 255];
            wel=0; busy_polls=1; program_count=program_count+1;
        end
        if(opcode==8'h05 && busy_polls!=0) busy_polls=busy_polls-1;
        miso=1;
    end
endmodule
