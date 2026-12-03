`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// CPU/GPU 共用的 BACK 事务子系统。该文件只做结构连接：入口、TX环、执行器、
// RX环和响应分发分别放在独立模块中。Switcher 最终只看到下面的一根 back_* 总线。
// 数据流：CPU 邮箱/GPU -> ingress -> TX -> engine -> Switcher/PHY；
// 完成流：PHY -> engine -> RX -> dispatcher -> CPU 邮箱/GPU。
// CPU 邮箱的 clk 与其余事务模块的 phy_clk 不同，跨域只在 cpuMmio 内处理。
// HDMI 的 FRONT 读请求不经过本模块，也不会占用 TX/RX 槽位。
module psramBackFabric (
    input  wire        clk,
    input  wire        phy_clk,
    input  wire        reset_n,
    input  wire        phy_reset_n,
    input  wire        accept_enable,
    input  wire        init_done_phy,

    input  wire        mmio_valid,
    output wire        mmio_ready,
    input  wire [11:0] mmio_addr,
    input  wire [31:0] mmio_wdata,
    input  wire [ 3:0] mmio_wstrb,
    output wire [31:0] mmio_rdata,

    input  wire        gpu_req_valid,
    output wire        gpu_req_ready,
    input  wire        gpu_req_write,
    input  wire [15:0] gpu_req_tag,
    input  wire [21:0] gpu_req_addr,
    input  wire [ 7:0] gpu_req_length,
    input  wire [15:0] gpu_req_flags,
    input  wire        gpu_w_valid,
    output wire        gpu_w_ready,
    input  wire [15:0] gpu_w_data,
    input  wire [ 1:0] gpu_w_mask,
    input  wire        gpu_w_last,
    output wire        gpu_submit_done,
    output wire        gpu_submit_error,

    output wire        gpu_rsp_valid,
    input  wire        gpu_rsp_ready,
    output wire        gpu_rsp_write,
    output wire [15:0] gpu_rsp_tag,
    output wire [ 7:0] gpu_rsp_status,
    output wire [ 7:0] gpu_rsp_length,
    output wire        gpu_r_valid,
    input  wire        gpu_r_ready,
    output wire [15:0] gpu_r_data,
    output wire        gpu_r_last,

    output wire        back_cmd_valid,
    input  wire        back_cmd_ready,
    output wire        back_cmd_write,
    output wire [21:0] back_cmd_addr,
    output wire [ 6:0] back_cmd_words,
    output wire [15:0] back_w_data,
    output wire [ 1:0] back_w_mask,
    input  wire        back_w_take,
    input  wire [15:0] back_r_data,
    input  wire        back_r_valid,
    input  wire        back_r_last,
    input  wire        back_done,
    output wire        back_abort,

    output wire        quiescent,
    output wire        busy,
    output wire [ 3:0] tx_level,
    output wire [ 3:0] rx_level,
    output wire        overflow_sticky,
    output wire        timeout_sticky
);
    wire cpuReqValid, cpuReqReady, cpuReqWrite;
    wire [15:0] cpuReqTag;
    wire [21:0] cpuReqAddr;
    wire [7:0] cpuReqLength;
    wire [15:0] cpuReqFlags;
    wire cpuWvalid, cpuWready, cpuWlast;
    wire [15:0] cpuWdata;
    wire [1:0] cpuWmask;
    wire cpuSubmitDone, cpuSubmitError;
    wire cpuRspValid, cpuRspReady, cpuRspWrite;
    wire [15:0] cpuRspTag;
    wire [7:0] cpuRspStatus;
    wire [31:0] cpuRspData;
    wire clearErrors;

    wire txReserveValid, txReserveReady;
    wire txWriteValid;
    wire [6:0] txWriteOffset;
    wire [17:0] txWriteWord;
    wire txCommit, txAbort, txFillActive;
    wire txFrameValid, txReadValid, txReadWordValid, txPop;
    wire [6:0] txReadOffset;
    wire [17:0] txReadWord;
    wire txFull, txEmpty, txQuiescent;

    wire rxReserveValid, rxReserveReady;
    wire rxWriteValid;
    wire [6:0] rxWriteOffset;
    wire [17:0] rxWriteWord;
    wire rxCommit, rxAbort, rxReserveActive;
    wire rxFrameValid, rxReadValid, rxReadWordValid, rxPop;
    wire [6:0] rxReadOffset;
    wire [17:0] rxReadWord;
    wire rxFull, rxEmpty;

    wire ingressBusy;
    wire engineBusy, engineIdle;
    wire dispatcherBusy;

    psramCpuMMIO cpuMmio (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .phy_reset_n(phy_reset_n),
        .mmio_valid(mmio_valid), .mmio_ready(mmio_ready),
        .mmio_addr(mmio_addr), .mmio_wdata(mmio_wdata),
        .mmio_wstrb(mmio_wstrb), .mmio_rdata(mmio_rdata),
        .cpu_req_valid(cpuReqValid), .cpu_req_ready(cpuReqReady),
        .cpu_req_write(cpuReqWrite), .cpu_req_tag(cpuReqTag),
        .cpu_req_addr(cpuReqAddr), .cpu_req_length(cpuReqLength),
        .cpu_req_flags(cpuReqFlags),
        .cpu_w_valid(cpuWvalid), .cpu_w_ready(cpuWready),
        .cpu_w_data(cpuWdata), .cpu_w_mask(cpuWmask),
        .cpu_w_last(cpuWlast), .cpu_submit_done(cpuSubmitDone),
        .cpu_submit_error(cpuSubmitError),
        .cpu_rsp_valid(cpuRspValid), .cpu_rsp_ready(cpuRspReady),
        .cpu_rsp_write(cpuRspWrite), .cpu_rsp_tag(cpuRspTag),
        .cpu_rsp_status(cpuRspStatus), .cpu_rsp_data(cpuRspData),
        .init_done_phy(init_done_phy),
        .tx_level_phy(tx_level), .rx_level_phy(rx_level),
        .fabric_overflow_phy(overflow_sticky),
        .timeout_phy(timeout_sticky), .clear_errors_phy(clearErrors)
    );

    psramRequestIngress ingress (
        .clk(phy_clk), .reset_n(phy_reset_n), .accept_enable(accept_enable),
        .cpu_req_valid(cpuReqValid), .cpu_req_ready(cpuReqReady),
        .cpu_req_write(cpuReqWrite), .cpu_req_tag(cpuReqTag),
        .cpu_req_addr(cpuReqAddr), .cpu_req_length(cpuReqLength),
        .cpu_req_flags(cpuReqFlags), .cpu_w_valid(cpuWvalid),
        .cpu_w_ready(cpuWready), .cpu_w_data(cpuWdata),
        .cpu_w_mask(cpuWmask), .cpu_w_last(cpuWlast),
        .cpu_submit_done(cpuSubmitDone), .cpu_submit_error(cpuSubmitError),
        .gpu_req_valid(gpu_req_valid), .gpu_req_ready(gpu_req_ready),
        .gpu_req_write(gpu_req_write), .gpu_req_tag(gpu_req_tag),
        .gpu_req_addr(gpu_req_addr), .gpu_req_length(gpu_req_length),
        .gpu_req_flags(gpu_req_flags), .gpu_w_valid(gpu_w_valid),
        .gpu_w_ready(gpu_w_ready), .gpu_w_data(gpu_w_data),
        .gpu_w_mask(gpu_w_mask), .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done),
        .gpu_submit_error(gpu_submit_error),
        .ring_reserve_valid(txReserveValid),
        .ring_reserve_ready(txReserveReady),
        .ring_write_valid(txWriteValid), .ring_write_offset(txWriteOffset),
        .ring_write_word(txWriteWord), .ring_commit(txCommit),
        .ring_abort(txAbort), .busy(ingressBusy),
        .overflow_sticky(overflow_sticky), .clear_errors(clearErrors)
    );

    psramTxRing txRing (
        .clk(phy_clk), .reset_n(phy_reset_n),
        .reserve_valid(txReserveValid), .reserve_ready(txReserveReady),
        .write_valid(txWriteValid), .write_offset(txWriteOffset),
        .write_word(txWriteWord), .commit(txCommit), .abort(txAbort),
        .fill_active(txFillActive), .frame_valid(txFrameValid),
        .read_valid(txReadValid), .read_offset(txReadOffset),
        .read_word(txReadWord), .read_word_valid(txReadWordValid),
        .pop(txPop), .level(tx_level), .full(txFull), .empty(txEmpty),
        .quiescent(txQuiescent)
    );

    psramTransactionEngine engine (
        .clk(phy_clk), .reset_n(phy_reset_n),
        .tx_frame_valid(txFrameValid), .tx_read_valid(txReadValid),
        .tx_read_offset(txReadOffset), .tx_read_word(txReadWord),
        .tx_read_word_valid(txReadWordValid), .tx_pop(txPop),
        .rx_reserve_valid(rxReserveValid),
        .rx_reserve_ready(rxReserveReady),
        .rx_write_valid(rxWriteValid), .rx_write_offset(rxWriteOffset),
        .rx_write_word(rxWriteWord), .rx_commit(rxCommit),
        .rx_abort(rxAbort),
        .back_cmd_valid(back_cmd_valid), .back_cmd_ready(back_cmd_ready),
        .back_cmd_write(back_cmd_write), .back_cmd_addr(back_cmd_addr),
        .back_cmd_words(back_cmd_words), .back_w_data(back_w_data),
        .back_w_mask(back_w_mask), .back_w_take(back_w_take),
        .back_r_data(back_r_data), .back_r_valid(back_r_valid),
        .back_r_last(back_r_last), .back_done(back_done),
        .back_abort(back_abort), .busy(engineBusy), .idle(engineIdle),
        .timeout_sticky(timeout_sticky), .clear_errors(clearErrors)
    );

    psramRxRing rxRing (
        .clk(phy_clk), .reset_n(phy_reset_n),
        .reserve_valid(rxReserveValid), .reserve_ready(rxReserveReady),
        .write_valid(rxWriteValid), .write_offset(rxWriteOffset),
        .write_word(rxWriteWord), .commit(rxCommit), .abort(rxAbort),
        .reserve_active(rxReserveActive), .frame_valid(rxFrameValid),
        .read_valid(rxReadValid), .read_offset(rxReadOffset),
        .read_word(rxReadWord), .read_word_valid(rxReadWordValid),
        .pop(rxPop), .level(rx_level), .full(rxFull), .empty(rxEmpty)
    );

    psramResponseDispatcher dispatcher (
        .clk(phy_clk), .reset_n(phy_reset_n),
        .rx_frame_valid(rxFrameValid), .rx_read_valid(rxReadValid),
        .rx_read_offset(rxReadOffset), .rx_read_word(rxReadWord),
        .rx_read_word_valid(rxReadWordValid), .rx_pop(rxPop),
        .cpu_rsp_valid(cpuRspValid), .cpu_rsp_ready(cpuRspReady),
        .cpu_rsp_write(cpuRspWrite), .cpu_rsp_tag(cpuRspTag),
        .cpu_rsp_status(cpuRspStatus), .cpu_rsp_data(cpuRspData),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(gpu_rsp_ready),
        .gpu_rsp_write(gpu_rsp_write), .gpu_rsp_tag(gpu_rsp_tag),
        .gpu_rsp_status(gpu_rsp_status), .gpu_rsp_length(gpu_rsp_length),
        .gpu_r_valid(gpu_r_valid), .gpu_r_ready(gpu_r_ready),
        .gpu_r_data(gpu_r_data), .gpu_r_last(gpu_r_last),
        .busy(dispatcherBusy)
    );

    // 只用 BACK 提交路径定义排空：无 pending/填帧、TX 已空、执行器空闲。
    // RX 响应仍可在分发中；换帧只需保证旧 BACK 不再有物理写事务。
    assign quiescent = txQuiescent && engineIdle && !ingressBusy;
    assign busy = !quiescent;

    wire unused = &{1'b0, txFillActive, txFull, txEmpty, rxReserveActive,
                    rxFull, rxEmpty, dispatcherBusy};
endmodule

`default_nettype wire
