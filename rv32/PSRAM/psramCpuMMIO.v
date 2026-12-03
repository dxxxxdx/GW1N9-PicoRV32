`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// CPU 的 PSRAM 事务 MMIO 邮箱。CPU 不再直接寻址 4 MiB BACK 窗口；软件先
// 写地址/数据/字节使能，再提交一条固定 4 字节请求。一次只允许一个 CPU
// 请求在途，因此 32 bit 回包寄存器不会被后来的读取覆盖。
// 本模块的 ready 仅确认一次 MMIO 寄存器访问；实际 PSRAM 完成必须轮询
// STATUS.responseValid，并检查 RESPONSE.status。SUBMIT 后的 busy 表示从
// CPU 邮箱到回包之间整条链仍被占用，不等于 TX 环或 PHY 当前是否忙。
module psramCpuMMIO (
    input  wire        clk,
    input  wire        phy_clk,
    input  wire        reset_n,
    input  wire        phy_reset_n,

    input  wire        mmio_valid,
    output reg         mmio_ready,
    input  wire [11:0] mmio_addr,
    input  wire [31:0] mmio_wdata,
    input  wire [ 3:0] mmio_wstrb,
    output reg  [31:0] mmio_rdata,

    output wire        cpu_req_valid,
    input  wire        cpu_req_ready,
    output wire        cpu_req_write,
    output wire [15:0] cpu_req_tag,
    output wire [21:0] cpu_req_addr,
    output wire [ 7:0] cpu_req_length,
    output wire [15:0] cpu_req_flags,
    output wire        cpu_w_valid,
    input  wire        cpu_w_ready,
    output reg  [15:0] cpu_w_data,
    output reg  [ 1:0] cpu_w_mask,
    output wire        cpu_w_last,
    input  wire        cpu_submit_done,
    input  wire        cpu_submit_error,

    input  wire        cpu_rsp_valid,
    output wire        cpu_rsp_ready,
    input  wire        cpu_rsp_write,
    input  wire [15:0] cpu_rsp_tag,
    input  wire [ 7:0] cpu_rsp_status,
    input  wire [31:0] cpu_rsp_data,

    input  wire        init_done_phy,
    input  wire [ 3:0] tx_level_phy,
    input  wire [ 3:0] rx_level_phy,
    input  wire        fabric_overflow_phy,
    input  wire        timeout_phy,
    output reg         clear_errors_phy
);
    localparam [1:0] P_IDLE = 2'd0,
                     P_REQ  = 2'd1,
                     P_DATA = 2'd2,
                     P_WAIT = 2'd3;

    localparam [31:0] MMIO_MAGIC = 32'h5052_5131; // ASCII "PRQ1"

    // ------------------------------------------------------------- CPU clock
    // 寄存器偏移（每项 4 字节）：0 MAGIC、1 STATUS、2 ADDRESS、
    // 3 WRITE_DATA、4 WRITE_STROBE、5 COMMAND、6 READ_DATA、
    // 7 RESPONSE、8 LEVELS。COMMAND[0] 提交，[1] 写方向，
    // [2] 清 responseValid，[3] 清错误粘滞位。
    // addressReg 等是可由软件继续改写的配置寄存器；mailbox* 是 SUBMIT
    // 时拍下的快照，在本次回包之前保持不变，供 PHY 域安全读取。
    reg [21:0] addressReg;
    reg [31:0] writeDataReg;
    reg [ 3:0] writeStrobeReg;
    reg [21:0] mailboxAddress;
    reg [31:0] mailboxData;
    reg [ 3:0] mailboxStrobe;
    reg        mailboxWrite;
    reg [15:0] mailboxTag;
    reg [15:0] nextTag;
    reg        requestToggleCpu;
    reg        requestBusyCpu;
    reg        responseValidCpu;
    reg [ 7:0] responseStatusCpu;
    reg [15:0] responseTagCpu;
    reg [31:0] responseDataCpu;
    reg        responseWriteCpu;
    reg        overflowCpu;
    reg        mmioSeen;
    reg        clearToggleCpu;

    reg responseMetaCpu, responseSyncCpu, responseSeenCpu;
    reg initMetaCpu, initSyncCpu;
    reg [3:0] txLevelMetaCpu, txLevelSyncCpu;
    reg [3:0] rxLevelMetaCpu, rxLevelSyncCpu;
    reg overflowMetaCpu, overflowSyncCpu;
    reg timeoutMetaCpu, timeoutSyncCpu;

    reg [31:0] responseDataPhy;
    reg [ 7:0] responseStatusPhy;
    reg [15:0] responseTagPhy;
    reg        responseWritePhy;
    reg        responseTogglePhy;

    wire mmioWrite = |mmio_wstrb;
    wire commandSubmit = mmio_wdata[0];
    wire commandWrite = mmio_wdata[1];
    wire commandClearResponse = mmio_wdata[2];
    wire commandClearErrors = mmio_wdata[3];

    // 单比特 toggle 经两级触发器同步，多位结果靠“发送端保持不变直到下一笔”
    // 的邮箱协议跨域；不是把 32 bit 数据逐位独立同步。TX/RX level 仅用于
    // 状态显示，逐位同步的瞬时读数不参与事务正确性判断。
    always @(posedge clk) begin
        mmio_ready <= 1'b0;
        responseMetaCpu <= responseTogglePhy;
        responseSyncCpu <= responseMetaCpu;
        initMetaCpu <= init_done_phy;
        initSyncCpu <= initMetaCpu;
        txLevelMetaCpu <= tx_level_phy;
        txLevelSyncCpu <= txLevelMetaCpu;
        rxLevelMetaCpu <= rx_level_phy;
        rxLevelSyncCpu <= rxLevelMetaCpu;
        overflowMetaCpu <= fabric_overflow_phy;
        overflowSyncCpu <= overflowMetaCpu;
        timeoutMetaCpu <= timeout_phy;
        timeoutSyncCpu <= timeoutMetaCpu;

        if (!reset_n) begin
            addressReg <= 22'd0;
            writeDataReg <= 32'd0;
            writeStrobeReg <= 4'hf;
            mailboxAddress <= 22'd0;
            mailboxData <= 32'd0;
            mailboxStrobe <= 4'd0;
            mailboxWrite <= 1'b0;
            mailboxTag <= 16'd0;
            nextTag <= 16'd0;
            requestToggleCpu <= 1'b0;
            requestBusyCpu <= 1'b0;
            responseValidCpu <= 1'b0;
            responseStatusCpu <= `PSRAM_STATUS_OK;
            responseTagCpu <= 16'd0;
            responseDataCpu <= 32'd0;
            responseWriteCpu <= 1'b0;
            overflowCpu <= 1'b0;
            mmioSeen <= 1'b0;
            clearToggleCpu <= 1'b0;
            responseMetaCpu <= 1'b0;
            responseSyncCpu <= 1'b0;
            responseSeenCpu <= 1'b0;
            initMetaCpu <= 1'b0;
            initSyncCpu <= 1'b0;
            txLevelMetaCpu <= 4'd0;
            txLevelSyncCpu <= 4'd0;
            rxLevelMetaCpu <= 4'd0;
            rxLevelSyncCpu <= 4'd0;
            overflowMetaCpu <= 1'b0;
            overflowSyncCpu <= 1'b0;
            timeoutMetaCpu <= 1'b0;
            timeoutSyncCpu <= 1'b0;
        end else begin
            if (!mmio_valid)
                mmioSeen <= 1'b0;

            if (responseSyncCpu != responseSeenCpu) begin
                responseSeenCpu <= responseSyncCpu;
                responseDataCpu <= responseDataPhy;
                responseStatusCpu <= responseStatusPhy;
                responseTagCpu <= responseTagPhy;
                responseWriteCpu <= responseWritePhy;
                responseValidCpu <= 1'b1;
                requestBusyCpu <= 1'b0;
            end

            // mmio_valid 若保持数拍，只应应答一次；撤销后才允许下一次访问。
            if (mmio_valid && !mmioSeen) begin
                mmioSeen <= 1'b1;
                mmio_ready <= 1'b1;
                if (mmioWrite) begin
                    case (mmio_addr[5:2])
                        4'd2: begin
                            if (mmio_wstrb[0]) addressReg[7:0] <= mmio_wdata[7:0];
                            if (mmio_wstrb[1]) addressReg[15:8] <= mmio_wdata[15:8];
                            if (mmio_wstrb[2]) addressReg[21:16] <= mmio_wdata[21:16];
                        end
                        4'd3: begin
                            if (mmio_wstrb[0]) writeDataReg[7:0] <= mmio_wdata[7:0];
                            if (mmio_wstrb[1]) writeDataReg[15:8] <= mmio_wdata[15:8];
                            if (mmio_wstrb[2]) writeDataReg[23:16] <= mmio_wdata[23:16];
                            if (mmio_wstrb[3]) writeDataReg[31:24] <= mmio_wdata[31:24];
                        end
                        4'd4: if (mmio_wstrb[0])
                            writeStrobeReg <= mmio_wdata[3:0];
                        4'd5: if (mmio_wstrb[0]) begin
                            if (commandClearResponse)
                                responseValidCpu <= 1'b0;
                            if (commandClearErrors) begin
                                overflowCpu <= 1'b0;
                                clearToggleCpu <= ~clearToggleCpu;
                            end
                            if (commandSubmit) begin
                                // 已有在途事务或上次回包未清除时禁止覆盖邮箱。
                                // 无法提交会置 overflow；软件应先处理旧回包。
                                if (!requestBusyCpu && !responseValidCpu &&
                                    initSyncCpu) begin
                                    mailboxWrite <= commandWrite;
                                    mailboxAddress <= addressReg;
                                    mailboxData <= writeDataReg;
                                    mailboxStrobe <= writeStrobeReg;
                                    mailboxTag <= nextTag;
                                    nextTag <= nextTag + 16'd1;
                                    requestToggleCpu <= ~requestToggleCpu;
                                    requestBusyCpu <= 1'b1;
                                end else begin
                                    overflowCpu <= 1'b1;
                                end
                            end
                        end
                        default: begin end
                    endcase
                end
            end

            if (overflowSyncCpu)
                overflowCpu <= 1'b1;
        end
    end

    // STATUS 低位依次是 busy/responseValid/overflow/timeout；中间
    // 带 TX/RX level，高位携带最近一次响应状态。LEVELS 另含 initDone。
    always @* begin
        case (mmio_addr[5:2])
            4'd0: mmio_rdata = MMIO_MAGIC;
            4'd1: mmio_rdata = {10'd0, responseStatusCpu,
                                rxLevelSyncCpu, txLevelSyncCpu,
                                2'd0, timeoutSyncCpu,
                                overflowCpu, responseValidCpu,
                                requestBusyCpu};
            4'd2: mmio_rdata = {10'd0, addressReg};
            4'd3: mmio_rdata = writeDataReg;
            4'd4: mmio_rdata = {28'd0, writeStrobeReg};
            4'd5: mmio_rdata = 32'd0;
            4'd6: mmio_rdata = responseDataCpu;
            4'd7: mmio_rdata = {7'd0, responseWriteCpu,
                                responseStatusCpu, responseTagCpu};
            4'd8: mmio_rdata = {16'd0, 7'd0, initSyncCpu,
                                rxLevelSyncCpu, txLevelSyncCpu};
            default: mmio_rdata = 32'd0;
        endcase
    end

    // ------------------------------------------------------------- PHY clock
    reg reqMetaPhy, reqSyncPhy, reqSeenPhy;
    reg clearMetaPhy, clearSyncPhy, clearSeenPhy;
    reg [1:0] phyState;
    reg [1:0] writeBeat;
    reg [21:0] addressPhy;
    reg [31:0] writeDataPhy;
    reg [ 3:0] writeStrobePhy;
    reg        writePhy;
    reg [15:0] tagPhy;

    assign cpu_req_valid = phyState == P_REQ;
    assign cpu_req_write = writePhy;
    assign cpu_req_tag = tagPhy;
    assign cpu_req_addr = addressPhy;
    assign cpu_req_length = 8'd4;
    assign cpu_req_flags = 16'd0;
    assign cpu_w_valid = phyState == P_DATA;
    assign cpu_w_last = addressPhy[0] ? writeBeat == 2'd2 :
                                           writeBeat == 2'd1;
    assign cpu_rsp_ready = phyState == P_WAIT;

    // 物理侧按 16 bit、偶地址对齐传输。偶地址的 4 字节占两组 16 bit；
    // 奇地址占三组，首尾被掩码保护。w_mask 的 1 表示不写，故要对软件
    // writeStrobe 的“1 表示写”取反。这里仅整理载荷，不直接驱动 PHY。
    always @* begin
        cpu_w_data = 16'd0;
        cpu_w_mask = 2'b11;
        if (!addressPhy[0]) begin
            if (writeBeat == 2'd0) begin
                cpu_w_data = writeDataPhy[15:0];
                cpu_w_mask = ~writeStrobePhy[1:0];
            end else begin
                cpu_w_data = writeDataPhy[31:16];
                cpu_w_mask = ~writeStrobePhy[3:2];
            end
        end else begin
            case (writeBeat)
                2'd0: begin
                    cpu_w_data = {writeDataPhy[7:0], 8'd0};
                    cpu_w_mask = {~writeStrobePhy[0], 1'b1};
                end
                2'd1: begin
                    cpu_w_data = writeDataPhy[23:8];
                    cpu_w_mask = {~writeStrobePhy[2], ~writeStrobePhy[1]};
                end
                default: begin
                    cpu_w_data = {8'd0, writeDataPhy[31:24]};
                    cpu_w_mask = {1'b1, ~writeStrobePhy[3]};
                end
            endcase
        end
    end

    // PHY 域先看到同步后的请求 toggle，再读保持稳定的 mailbox* 快照。
    // P_REQ 的 ready 只表示 ingress 已收下描述符；P_DATA 送完写载荷后
    // 仍须进入 P_WAIT，直到 RX 分发器返回同一事务的最终完成。
    always @(posedge phy_clk) begin
        reqMetaPhy <= requestToggleCpu;
        reqSyncPhy <= reqMetaPhy;
        clearMetaPhy <= clearToggleCpu;
        clearSyncPhy <= clearMetaPhy;
        clear_errors_phy <= 1'b0;

        if (!phy_reset_n) begin
            reqMetaPhy <= 1'b0;
            reqSyncPhy <= 1'b0;
            reqSeenPhy <= 1'b0;
            clearMetaPhy <= 1'b0;
            clearSyncPhy <= 1'b0;
            clearSeenPhy <= 1'b0;
            clear_errors_phy <= 1'b0;
            phyState <= P_IDLE;
            writeBeat <= 2'd0;
            addressPhy <= 22'd0;
            writeDataPhy <= 32'd0;
            writeStrobePhy <= 4'd0;
            writePhy <= 1'b0;
            tagPhy <= 16'd0;
            responseDataPhy <= 32'd0;
            responseStatusPhy <= `PSRAM_STATUS_OK;
            responseTagPhy <= 16'd0;
            responseWritePhy <= 1'b0;
            responseTogglePhy <= 1'b0;
        end else begin
            if (clearSyncPhy != clearSeenPhy) begin
                clearSeenPhy <= clearSyncPhy;
                clear_errors_phy <= 1'b1;
            end

            case (phyState)
                P_IDLE: begin
                    if (reqSyncPhy != reqSeenPhy) begin
                        reqSeenPhy <= reqSyncPhy;
                        addressPhy <= mailboxAddress;
                        writeDataPhy <= mailboxData;
                        writeStrobePhy <= mailboxStrobe;
                        writePhy <= mailboxWrite;
                        tagPhy <= mailboxTag;
                        writeBeat <= 2'd0;
                        phyState <= P_REQ;
                    end
                end

                P_REQ: begin
                    if (cpu_req_valid && cpu_req_ready) begin
                        if (writePhy)
                            phyState <= P_DATA;
                        else
                            phyState <= P_WAIT;
                    end
                end

                P_DATA: begin
                    if (cpu_w_valid && cpu_w_ready) begin
                        if (cpu_w_last)
                            phyState <= P_WAIT;
                        else
                            writeBeat <= writeBeat + 2'd1;
                    end
                end

                P_WAIT: begin
                    // submit_error 是入口填帧失败；正常路径必须等响应帧，
                    // 不能把 cpu_submit_done（TX commit）误当物理完成。
                    if (cpu_submit_error) begin
                        responseDataPhy <= 32'd0;
                        responseStatusPhy <= `PSRAM_STATUS_ABORTED;
                        responseTagPhy <= tagPhy;
                        responseWritePhy <= writePhy;
                        responseTogglePhy <= ~responseTogglePhy;
                        phyState <= P_IDLE;
                    end else if (cpu_rsp_valid && cpu_rsp_ready) begin
                        responseDataPhy <= cpu_rsp_data;
                        responseStatusPhy <= cpu_rsp_status;
                        responseTagPhy <= cpu_rsp_tag;
                        responseWritePhy <= cpu_rsp_write;
                        responseTogglePhy <= ~responseTogglePhy;
                        phyState <= P_IDLE;
                    end
                end

                default: phyState <= P_IDLE;
            endcase
        end
    end

    wire unused = cpu_submit_done;
endmodule

`default_nettype wire
