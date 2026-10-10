`timescale 1ns / 1ps
`default_nettype none

// 一块CPU可动态读写、GPU可读写的2 KiB BSRAM。
// MMIO +0x100..+0x7ff 映射前1792字节字模；最后256字节保留为GPU工作区，
// CPU页面不开放。CPU请求跨到80 MHz域后优先占用RAM端口；没有CPU请求时，
// GPU可读字模或写自己的scratch。GPU不得同拍读写同一地址。
module gpuFontMemory (
    input  wire        clk,
    input  wire        phy_clk,
    input  wire        reset_n,

    input  wire        mmio_valid,
    output reg         mmio_ready,
    input  wire [11:0] mmio_addr,
    input  wire [31:0] mmio_wdata,
    input  wire [ 3:0] mmio_wstrb,
    output reg  [31:0] mmio_rdata,

    input  wire        gpu_read_valid,
    output wire        gpu_read_ready,
    input  wire [ 9:0] gpu_read_word_addr,
    output wire [15:0] gpu_read_data,
    output reg         gpu_read_data_valid,

    input  wire        gpu_write_valid,
    output wire        gpu_write_ready,
    input  wire [ 9:0] gpu_write_word_addr,
    input  wire [15:0] gpu_write_data,
    // 这里是byte strobe：1表示写入；与PSRAM w_mask的极性相反。
    input  wire [ 1:0] gpu_write_strobe,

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
    localparam [31:0] FONT_MAGIC = 32'h464e_5431; // ASCII "FNT1"

    // ------------------------------------------------------------- CPU clock
    reg [1:0] mmioState;
    reg [10:0] requestByteOffset;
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
    wire fontWindow = mmio_addr >= 12'h100 && mmio_addr < 12'h800;

    always @(posedge clk) begin
        mmio_ready <= 1'b0;
        ackMetaCpu <= ackTogglePhy;
        ackSyncCpu <= ackMetaCpu;
        busyMetaCpu <= operationBusyPhy;
        busySyncCpu <= busyMetaCpu;

        if (!reset_n) begin
            mmioState <= M_IDLE;
            requestByteOffset <= 11'd0;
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
                            requestByteOffset <= mmio_addr[10:0] - 11'h100;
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
            case (mmio_addr[5:2])
                4'd0: mmio_rdata = FONT_MAGIC;
                4'd1: mmio_rdata = {30'd0, cpu_write_busy,
                                     gpu_read_data_valid};
                4'd2: mmio_rdata = 32'd1792;
                4'd3: mmio_rdata = 32'd256;
                default: mmio_rdata = 32'd0;
            endcase
        end
    end

    // ------------------------------------------------------------- PHY clock
    reg reqMetaPhy, reqSyncPhy, reqSeenPhy;
    reg [2:0] operationState;
    reg [10:0] byteOffsetPhy;
    reg [31:0] dataPhy;
    reg [3:0] strobePhy;

    wire [31:0] ramReadData;
    always @(posedge phy_clk) begin
        reqMetaPhy <= requestToggleCpu;
        reqSyncPhy <= reqMetaPhy;
        if (!reset_n) begin
            reqMetaPhy <= 1'b0;
            reqSyncPhy <= 1'b0;
            reqSeenPhy <= 1'b0;
            ackTogglePhy <= 1'b0;
            operationState <= O_IDLE;
            byteOffsetPhy <= 11'd0;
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
    wire cpuPortIdle = operationState == O_IDLE &&
                       reqSyncPhy == reqSeenPhy;
    assign gpu_read_ready = cpuPortIdle;
    assign gpu_write_ready = cpuPortIdle;

    wire writeLow = operationState == O_WRITE_LOW;
    wire writeHigh = operationState == O_WRITE_HIGH;
    wire cpuRamWriteEnable = (writeLow && |strobePhy[1:0]) ||
                             (writeHigh && |strobePhy[3:2]);
    wire [9:0] writeWordAddress = byteOffsetPhy[10:1] +
                                  (writeHigh ? 10'd1 : 10'd0);
    wire [15:0] cpuWriteWordData = writeHigh ? dataPhy[31:16] :
                                                dataPhy[15:0];
    wire [1:0] cpuWriteByteEnable = writeHigh ? strobePhy[3:2] :
                                                strobePhy[1:0];
    wire gpuWriteFire = gpu_write_valid && gpu_write_ready;
    wire ramWriteEnable = cpuRamWriteEnable || gpuWriteFire;
    wire [9:0] ramWriteWordAddress = cpuRamWriteEnable ? writeWordAddress :
                                                               gpu_write_word_addr;
    wire [15:0] ramWriteWordData = cpuRamWriteEnable ? cpuWriteWordData :
                                                               gpu_write_data;
    wire [1:0] ramWriteByteEnable = cpuRamWriteEnable ?
                                    cpuWriteByteEnable : gpu_write_strobe;

    wire cpuReadIssue = operationState == O_READ_LOW ||
                        operationState == O_READ_HIGH;
    wire [9:0] cpuReadWordAddress = byteOffsetPhy[10:1] +
        (operationState == O_READ_HIGH ? 10'd1 : 10'd0);
    wire gpuReadFire = gpu_read_valid && gpu_read_ready;
    wire [13:0] ramWriteAddress = {ramWriteWordAddress, 2'b00,
                                   ramWriteByteEnable};
    wire [13:0] ramReadAddress = cpuReadIssue ?
        {cpuReadWordAddress, 4'b0000} : {gpu_read_word_addr, 4'b0000};

    // 高云专用 SDPB，配置成1024 x 16半双口BSRAM。端口A由CPU跨域
    // 读写状态机的写半部使用，ADA[1:0]是两个8位byte-enable；端口B
    // 在CPU读和GPU读之间仲裁，同步读延迟一拍。移植时换成同容量的一写一读块RAM。
    SDPB fontRam (
        .DO(ramReadData), .DI({16'd0, ramWriteWordData}),
        .BLKSELA(3'b000), .BLKSELB(3'b000),
        .ADA(ramWriteAddress), .ADB(ramReadAddress),
        .CLKA(phy_clk), .CLKB(phy_clk),
        .CEA(ramWriteEnable), .CEB(cpuReadIssue || gpuReadFire), .OCE(1'b1),
        .RESETA(1'b0), .RESETB(!reset_n)
    );
    defparam fontRam.READ_MODE = 1'b0;
    defparam fontRam.BIT_WIDTH_0 = 16;
    defparam fontRam.BIT_WIDTH_1 = 16;
    defparam fontRam.BLK_SEL_0 = 3'b000;
    defparam fontRam.BLK_SEL_1 = 3'b000;
    defparam fontRam.RESET_MODE = "SYNC";

    assign gpu_read_data = ramReadData[15:0];
    always @(posedge phy_clk) begin
        if (!reset_n)
            gpu_read_data_valid <= 1'b0;
        else
            gpu_read_data_valid <= gpuReadFire;
    end
endmodule

`default_nettype wire
