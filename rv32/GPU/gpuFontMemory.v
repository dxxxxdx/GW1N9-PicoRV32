`timescale 1ns / 1ps
`default_nettype none

// 四块 1024x16 BSRAM：6 KiB 图块记录 + 2 KiB ASCII。
// CPU 32 位请求跨到 PHY 域后优先占端口；GPU 只有同步读接口。
// 局部 +0x0000 控制页，+0x1000..+0x2fff 为完整 8 KiB 数据窗口。
module gpuFontMemory (
    input  wire        clk,
    input  wire        phy_clk,
    input  wire        reset_n,

    input  wire        mmio_valid,
    output reg         mmio_ready,
    input  wire [13:0] mmio_addr,
    input  wire [31:0] mmio_wdata,
    input  wire [ 3:0] mmio_wstrb,
    output reg  [31:0] mmio_rdata,

    input  wire        gpu_read_valid,
    output reg         gpu_read_ready,
    input  wire [11:0] gpu_read_word_addr,
    output reg  [15:0] gpu_read_data,
    output reg         gpu_read_data_valid,

    output wire        cpu_write_busy
);
    localparam [1:0] M_IDLE = 2'd0,
                     M_WAIT = 2'd1,
                     M_RESP = 2'd2;
    localparam [2:0] O_IDLE          = 3'd0,
                     O_WRITE_LOW     = 3'd1,
                     O_WRITE_HIGH    = 3'd2,
                     O_READ_LOW      = 3'd3,
                     O_READ_HIGH     = 3'd4,
                     O_READ_COMPLETE = 3'd5;
    localparam [31:0] FONT_MAGIC = 32'h464e_5432; // ASCII "FNT2"

    // ------------------------------------------------------------- CPU clock
    reg [1:0] mmioState;
    reg [12:0] requestByteOffset;
    reg [31:0] requestData;
    reg [3:0] requestStrobe;
    reg requestWrite;
    reg requestToggleCpu;
    reg ackMetaCpu, ackSyncCpu, ackSeenCpu;
    reg busyMetaCpu, busySyncCpu;
    reg [31:0] readDataCpu;

    reg ackTogglePhy;
    reg [31:0] readDataPhy;
    wire operationBusyPhy;
    wire fontWindow = mmio_addr >= 14'h1000 && mmio_addr < 14'h3000;

    always @(posedge clk) begin
        mmio_ready <= 1'b0;
        ackMetaCpu <= ackTogglePhy;
        ackSyncCpu <= ackMetaCpu;
        busyMetaCpu <= operationBusyPhy;
        busySyncCpu <= busyMetaCpu;

        if (!reset_n) begin
            mmioState <= M_IDLE;
            requestByteOffset <= 13'd0;
            requestData <= 32'd0;
            requestStrobe <= 4'd0;
            requestWrite <= 1'b0;
            requestToggleCpu <= 1'b0;
            ackMetaCpu <= 1'b0;
            ackSyncCpu <= 1'b0;
            ackSeenCpu <= 1'b0;
            busyMetaCpu <= 1'b0;
            busySyncCpu <= 1'b0;
            readDataCpu <= 32'd0;
        end else begin
            case (mmioState)
                M_IDLE: begin
                    if (mmio_valid) begin
                        if (fontWindow) begin
                            // 参数在ack返回前保持不变，toggle只跨域通知一次。
                            requestByteOffset <= {mmio_addr[12:2], 2'b00} - 13'h1000;
                            requestData <= mmio_wdata;
                            requestStrobe <= mmio_wstrb;
                            requestWrite <= |mmio_wstrb;
                            requestToggleCpu <= ~requestToggleCpu;
                            mmioState <= M_WAIT;
                        end else begin
                            mmio_ready <= 1'b1;
                            mmioState <= M_RESP;
                        end
                    end
                end
                M_WAIT: begin
                    if (ackSyncCpu != ackSeenCpu) begin
                        ackSeenCpu <= ackSyncCpu;
                        if (!requestWrite)
                            readDataCpu <= readDataPhy;
                        mmio_ready <= 1'b1;
                        mmioState <= M_RESP;
                    end
                end
                M_RESP: begin
                    if (!mmio_valid)
                        mmioState <= M_IDLE;
                end
                default: mmioState <= M_IDLE;
            endcase
        end
    end

    always @* begin
        if (fontWindow) begin
            mmio_rdata = readDataCpu;
        end else begin
            case (mmio_addr[13:2])
                12'd0: mmio_rdata = FONT_MAGIC;
                12'd1: mmio_rdata = {30'd0, cpu_write_busy,
                                     gpu_read_data_valid};
                12'd2: mmio_rdata = 32'd8192;
                12'd3: mmio_rdata = 32'd6144;
                12'd4: mmio_rdata = 32'd2048;
                12'd5: mmio_rdata = 32'd160;
                default: mmio_rdata = 32'd0;
            endcase
        end
    end

    // ------------------------------------------------------------- PHY clock
    reg reqMetaPhy, reqSyncPhy, reqSeenPhy;
    reg [2:0] operationState;
    reg [12:0] byteOffsetPhy;
    reg [31:0] dataPhy;
    reg [3:0] strobePhy;

    wire [15:0] ramReadData;
    always @(posedge phy_clk) begin
        reqMetaPhy <= requestToggleCpu;
        reqSyncPhy <= reqMetaPhy;
        if (!reset_n) begin
            reqMetaPhy <= 1'b0;
            reqSyncPhy <= 1'b0;
            reqSeenPhy <= 1'b0;
            ackTogglePhy <= 1'b0;
            operationState <= O_IDLE;
            byteOffsetPhy <= 13'd0;
            dataPhy <= 32'd0;
            strobePhy <= 4'd0;
            readDataPhy <= 32'd0;
        end else begin
            case (operationState)
                O_IDLE: begin
                    if (reqSyncPhy != reqSeenPhy) begin
                        reqSeenPhy <= reqSyncPhy;
                        byteOffsetPhy <= requestByteOffset;
                        dataPhy <= requestData;
                        strobePhy <= requestStrobe;
                        operationState <= requestWrite ? O_WRITE_LOW :
                                                         O_READ_LOW;
                    end
                end
                O_WRITE_LOW: operationState <= O_WRITE_HIGH;
                O_WRITE_HIGH: begin
                    ackTogglePhy <= ~ackTogglePhy;
                    operationState <= O_IDLE;
                end
                // B口是同步读：发低半字地址，下拍取低半字并发高半字，
                // 再下拍取高半字，组成CPU的32位读回数据。
                O_READ_LOW: operationState <= O_READ_HIGH;
                O_READ_HIGH: begin
                    readDataPhy[15:0] <= ramReadData[15:0];
                    operationState <= O_READ_COMPLETE;
                end
                O_READ_COMPLETE: begin
                    readDataPhy[31:16] <= ramReadData[15:0];
                    ackTogglePhy <= ~ackTogglePhy;
                    operationState <= O_IDLE;
                end
                default: operationState <= O_IDLE;
            endcase
        end
    end

    assign operationBusyPhy = operationState != O_IDLE ||
                              reqSyncPhy != reqSeenPhy;
    assign cpu_write_busy = busySyncCpu;
    // 用第一级请求同步器提前撤销 ready，保证 CPU 请求进入操作状态前
    // GPU 已停止接收；寄存输出切断远端 GPU 状态机的组合控制路径。
    always @(posedge phy_clk) begin
        if (!reset_n) gpu_read_ready <= 1'b0;
        else gpu_read_ready <= operationState == O_IDLE && reqMetaPhy == reqSeenPhy;
    end
    wire writeLow = operationState == O_WRITE_LOW;
    wire writeHigh = operationState == O_WRITE_HIGH;
    wire ramWriteEnable = (writeLow && |strobePhy[1:0]) ||
                          (writeHigh && |strobePhy[3:2]);
    wire [11:0] writeWordAddress = byteOffsetPhy[12:1] +
                                   (writeHigh ? 12'd1 : 12'd0);
    wire [15:0] ramWriteWordData = writeHigh ? dataPhy[31:16] : dataPhy[15:0];
    wire [1:0] ramWriteByteEnable = writeHigh ? strobePhy[3:2] : strobePhy[1:0];
    wire cpuReadIssue = operationState == O_READ_LOW ||
                        operationState == O_READ_HIGH;
    wire [11:0] cpuReadWordAddress = byteOffsetPhy[12:1] +
                                   (operationState == O_READ_HIGH ? 12'd1 : 12'd0);
    wire gpuReadFire = gpu_read_valid && gpu_read_ready;
    wire ramReadEnable = cpuReadIssue || gpuReadFire;
    wire [11:0] ramReadWordAddress = cpuReadIssue ? cpuReadWordAddress :
                                                        gpu_read_word_addr;
    wire [13:0] ramWriteAddress = {writeWordAddress[9:0], 2'b00, ramWriteByteEnable};
    wire [13:0] ramReadAddress = {ramReadWordAddress[9:0], 4'b0000};
    wire [31:0] bankData [0:3];
    reg [1:0] readBank;
    always @(posedge phy_clk) begin
        if (!reset_n) readBank <= 2'd0;
        else if (ramReadEnable) readBank <= ramReadWordAddress[11:10];
    end
    assign ramReadData = bankData[readBank][15:0];

    genvar bank;
    generate for (bank = 0; bank < 4; bank = bank + 1) begin: banks
        localparam [1:0] BANK_ID = bank[1:0];
        SDPB fontRam (
            .DO(bankData[bank]), .DI({16'd0, ramWriteWordData}),
            .BLKSELA(3'b000), .BLKSELB(3'b000),
            .ADA(ramWriteAddress), .ADB(ramReadAddress),
            .CLKA(phy_clk), .CLKB(phy_clk),
            .CEA(ramWriteEnable && writeWordAddress[11:10] == BANK_ID),
            .CEB(ramReadEnable && ramReadWordAddress[11:10] == BANK_ID), .OCE(1'b1),
            .RESETA(1'b0), .RESETB(!reset_n)
        );
        defparam fontRam.READ_MODE = 1'b0;
        defparam fontRam.BIT_WIDTH_0 = 16;
        defparam fontRam.BIT_WIDTH_1 = 16;
        defparam fontRam.BLK_SEL_0 = 3'b000;
        defparam fontRam.BLK_SEL_1 = 3'b000;
        defparam fontRam.RESET_MODE = "SYNC";
    end endgenerate

    // BSRAM 一拍同步读，再加一级返回寄存，隔开四块 RAM 选择与远端 GPU。
    reg gpuReadPending;
    always @(posedge phy_clk) begin
        if (!reset_n) begin
            gpuReadPending <= 1'b0;
            gpu_read_data_valid <= 1'b0;
            gpu_read_data <= 16'd0;
        end else begin
            gpuReadPending <= gpuReadFire;
            gpu_read_data_valid <= gpuReadPending;
            if (gpuReadPending) gpu_read_data <= ramReadData;
        end
    end
endmodule

`default_nettype wire
