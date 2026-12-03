`timescale 1ns / 1ps
`default_nettype none

// 完整PSRAM子系统：帧事务环、FRONT/BACK映射、两颗独立x8 PHY以及配置/交换
// MMIO。CPU不再拥有4 MiB直接映射窗口，只通过transaction MMIO提交4字节请求。
// clk 是 CPU/MMIO 域；phy_clk 是事务环、Switcher、两颗 PHY 的域；
// clk_p 只用于产生 PSRAM CK。transaction_* 进入 BACK 事务邮箱，
// hdmi_cmd_* 则直接进入 FRONT Switcher，不经过 TX/RX 环。
module psramSubsystem #(
    parameter integer PHY_FREQ_HZ = 80_000_000,
    parameter integer LATENCY = 3
) (
    input  wire        clk,
    input  wire        phy_clk,
    input  wire        clk_p,
    input  wire        reset_n,
    output wire [3:0]  ck_phase,

    input  wire        transaction_valid,
    output wire        transaction_ready,
    input  wire [11:0] transaction_addr,
    input  wire [31:0] transaction_wdata,
    input  wire [ 3:0] transaction_wstrb,
    output wire [31:0] transaction_rdata,

    input  wire        cfg_valid,
    output reg         cfg_ready,
    input  wire [11:0] cfg_addr,
    input  wire [31:0] cfg_wdata,
    input  wire [ 3:0] cfg_wstrb,
    output reg  [31:0] cfg_rdata,

    input  wire        swapcfg_valid,
    output reg         swapcfg_ready,
    input  wire [11:0] swapcfg_addr,
    input  wire [31:0] swapcfg_wdata,
    input  wire [ 3:0] swapcfg_wstrb,
    output reg  [31:0] swapcfg_rdata,

    input  wire        gpu_job_busy,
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

    input  wire        hdmi_cmd_valid,
    output wire        hdmi_cmd_ready,
    input  wire [21:0] hdmi_cmd_addr,
    input  wire [ 6:0] hdmi_cmd_words,
    output wire [15:0] hdmi_r_data,
    output wire        hdmi_r_valid,
    output wire        hdmi_r_last,
    output wire        hdmi_done,
    input  wire        hdmi_frame_done,
    output wire        frame_swap_request,
    output reg         hdmi_enable,

    output wire [1:0]  O_psram_ck,
    output wire [1:0]  O_psram_ck_n,
    output wire [1:0]  O_psram_cs_n,
    output wire [1:0]  O_psram_reset_n,
    inout  wire [1:0]  IO_psram_rwds,
    inout  wire [15:0] IO_psram_dq
);
    // --------------------------------------------------------------- PHY reset
    // 外部 reset_n 先同步释放到 phy_clk 域。后续 watchdog/相位重初始化
    // 只拉低 phyIoReset_n，重新启动命令管线和物理 I/O；事务环使用
    // phyReset_n，因而可以继续生成/消费错误完成而不被一起清空。
    reg [2:0] phyResetPipe = 3'b000;
    always @(posedge phy_clk)
        phyResetPipe <= {phyResetPipe[1:0], reset_n};
    wire phyReset_n = phyResetPipe[2];

    wire backAbort;
    reg [3:0] recoveryCount;
    always @(posedge phy_clk) begin
        if (!phyReset_n)
            recoveryCount <= 4'd0;
        else if (backAbort || phaseReinitPulsePhy)
            // watchdog中止物理事务时，短暂复位命令管线和两颗PHY，让接口重新
            // 完成固定寄存器初始化；PSRAM阵列内容不会被主动清除。
            recoveryCount <= 4'd15;
        else if (recoveryCount != 4'd0)
            recoveryCount <= recoveryCount - 4'd1;
    end
    wire phyIoReset_n = phyReset_n && recoveryCount == 4'd0;

    // 诊断时切换相位后重启两颗 PHY，使 CR0 写入也在所测相位执行。
    // 相位值经 ck_phase 输出给顶层时钟逻辑；重初始化事件以 toggle
    // 穿过 CPU/PHY 时钟域，避免短脉冲在目的域丢失。
    reg [3:0] ckPhaseCpu;
    assign ck_phase = ckPhaseCpu;
    reg phaseReinitToggleCpu;
    reg phaseReinitMetaPhy, phaseReinitSyncPhy, phaseReinitSeenPhy;
    wire phaseReinitPulsePhy = phaseReinitSyncPhy != phaseReinitSeenPhy;
    always @(posedge phy_clk) begin
        if (!phyReset_n) begin
            phaseReinitMetaPhy <= 1'b0;
            phaseReinitSyncPhy <= 1'b0;
            phaseReinitSeenPhy <= 1'b0;
        end else begin
            phaseReinitMetaPhy <= phaseReinitToggleCpu;
            phaseReinitSyncPhy <= phaseReinitMetaPhy;
            phaseReinitSeenPhy <= phaseReinitSyncPhy;
        end
    end

    // -------------------------------------------------------------- swap CDC
    // 软件请求交换与软帧末各用一个 toggle 跨域；真实 HDMI 帧末本来就在
    // PHY 域。Switcher 收到请求后还会等待 BACK 排空及下一帧边界。
    reg swapReqToggleCpu;
    reg softFrameToggleCpu;
    reg swapReqMetaPhy, swapReqSyncPhy, swapReqSeenPhy;
    reg softFrameMetaPhy, softFrameSyncPhy, softFrameSeenPhy;

    always @(posedge phy_clk) begin
        if (!phyReset_n) begin
            swapReqMetaPhy <= 1'b0;
            swapReqSyncPhy <= 1'b0;
            swapReqSeenPhy <= 1'b0;
            softFrameMetaPhy <= 1'b0;
            softFrameSyncPhy <= 1'b0;
            softFrameSeenPhy <= 1'b0;
        end else begin
            swapReqMetaPhy <= swapReqToggleCpu;
            swapReqSyncPhy <= swapReqMetaPhy;
            swapReqSeenPhy <= swapReqSyncPhy;
            softFrameMetaPhy <= softFrameToggleCpu;
            softFrameSyncPhy <= softFrameMetaPhy;
            softFrameSeenPhy <= softFrameSyncPhy;
        end
    end

    wire swapReqPulsePhy = swapReqSyncPhy != swapReqSeenPhy;
    wire softFramePulsePhy = softFrameSyncPhy != softFrameSeenPhy;
    wire frameDonePulsePhy = hdmi_frame_done || softFramePulsePhy;

    // ---------------------------------------------------------- BACK fabric
    wire backAcceptEnable;
    wire backQuiescent;
    wire backFabricBusy;
    wire [3:0] txLevel, rxLevel;
    wire fabricOverflow, fabricTimeout;
    wire backCmdValid, backCmdReady, backCmdWrite;
    wire [21:0] backCmdAddr;
    wire [6:0] backCmdWords;
    wire [15:0] backWdata, backRdata;
    wire [1:0] backWmask;
    wire backWtake, backRvalid, backRlast, backDone;
    wire phyInitDone0, phyInitDone1;
    // 初始化完成在 PHY 域再寄存一级，避免两颗 PHY 的状态输出直接扇出到
    // CPU 邮箱、入口和 GPU ready 链。
    reg bothPhyReady;
    reg fabricAcceptEnable;
    always @(posedge phy_clk) begin
        if (!phyReset_n) begin
            bothPhyReady <= 1'b0;
            fabricAcceptEnable <= 1'b0;
        end else begin
            bothPhyReady <= phyInitDone0 && phyInitDone1;
            // Switcher 对外仍是同拍封入口；Fabric 使用寄存后的许可，允许
            // 边界同拍最多再进一帧，随后由交换逻辑等待它正常排空。
            fabricAcceptEnable <= backAcceptEnable;
        end
    end

    psramBackFabric backFabric (
        .clk(clk), .phy_clk(phy_clk), .reset_n(reset_n),
        .phy_reset_n(phyReset_n),
        .accept_enable(fabricAcceptEnable), .init_done_phy(bothPhyReady),
        .mmio_valid(transaction_valid), .mmio_ready(transaction_ready),
        .mmio_addr(transaction_addr), .mmio_wdata(transaction_wdata),
        .mmio_wstrb(transaction_wstrb), .mmio_rdata(transaction_rdata),
        .gpu_req_valid(gpu_req_valid), .gpu_req_ready(gpu_req_ready),
        .gpu_req_write(gpu_req_write), .gpu_req_tag(gpu_req_tag),
        .gpu_req_addr(gpu_req_addr), .gpu_req_length(gpu_req_length),
        .gpu_req_flags(gpu_req_flags), .gpu_w_valid(gpu_w_valid),
        .gpu_w_ready(gpu_w_ready), .gpu_w_data(gpu_w_data),
        .gpu_w_mask(gpu_w_mask), .gpu_w_last(gpu_w_last),
        .gpu_submit_done(gpu_submit_done),
        .gpu_submit_error(gpu_submit_error),
        .gpu_rsp_valid(gpu_rsp_valid), .gpu_rsp_ready(gpu_rsp_ready),
        .gpu_rsp_write(gpu_rsp_write), .gpu_rsp_tag(gpu_rsp_tag),
        .gpu_rsp_status(gpu_rsp_status), .gpu_rsp_length(gpu_rsp_length),
        .gpu_r_valid(gpu_r_valid), .gpu_r_ready(gpu_r_ready),
        .gpu_r_data(gpu_r_data), .gpu_r_last(gpu_r_last),
        .back_cmd_valid(backCmdValid), .back_cmd_ready(backCmdReady),
        .back_cmd_write(backCmdWrite), .back_cmd_addr(backCmdAddr),
        .back_cmd_words(backCmdWords), .back_w_data(backWdata),
        .back_w_mask(backWmask), .back_w_take(backWtake),
        .back_r_data(backRdata), .back_r_valid(backRvalid),
        .back_r_last(backRlast), .back_done(backDone),
        .back_abort(backAbort), .quiescent(backQuiescent),
        .busy(backFabricBusy), .tx_level(txLevel), .rx_level(rxLevel),
        .overflow_sticky(fabricOverflow), .timeout_sticky(fabricTimeout)
    );

    // ------------------------------------------------------------- switcher
    wire switchCmdValid0, switchCmdReady0, switchWr0;
    wire [21:0] switchAddr0;
    wire [6:0] switchWords0;
    wire switchPipeBusy0;
    wire phyCmdValid0, phyCmdReady0, phyWr0;
    wire [21:0] phyAddr0;
    wire [6:0] phyWords0;
    wire [1:0] phyMask0;
    wire [15:0] phyDin0, phyDout0;
    wire phyWTake0, phyRvalid0, phyRlast0, phyBusy0, phyDone0;
    wire phyDiagReady0, phyDiagDone0;
    wire [15:0] phyDiagData0;
    wire [47:0] phyDiagTrace0;

    wire switchCmdValid1, switchCmdReady1, switchWr1;
    wire [21:0] switchAddr1;
    wire [6:0] switchWords1;
    wire switchPipeBusy1;
    wire phyCmdValid1, phyCmdReady1, phyWr1;
    wire [21:0] phyAddr1;
    wire [6:0] phyWords1;
    wire [1:0] phyMask1;
    wire [15:0] phyDin1, phyDout1;
    wire phyWTake1, phyRvalid1, phyRlast1, phyBusy1, phyDone1;
    wire phyDiagReady1, phyDiagDone1;
    wire [15:0] phyDiagData1;
    wire [47:0] phyDiagTrace1;

    wire switchBusy, switchBackActive, switchHdmiActive;
    wire switchSwapPending, switchSwapDoneToggle;
    wire [15:0] switchSwapCount;
    wire switchFrontDie, switchBackDie;

    // 历史定标 MMIO 兼容寄存器：低 4 bit 读 tap，高 4 bit 写 tap。
    // 值仍经两级同步送到两颗 PHY，但当前 psramPhy 不使用整拍 tap；
    // 实际板级采样/发射相位取决于顶层时钟相位配置。不要把写入此寄存器
    // 后的读回变化误判为物理采样点已经变化。
    reg [7:0] timingTapsCpu;
    reg [7:0] timingTapsMetaPhy;
    reg [7:0] timingTapsSyncPhy;
    always @(posedge phy_clk) begin
        if (!phyReset_n) begin
            timingTapsMetaPhy <= 8'h70;
            timingTapsSyncPhy <= 8'h70;
        end else begin
            timingTapsMetaPhy <= timingTapsCpu;
            timingTapsSyncPhy <= timingTapsMetaPhy;
        end
    end

    // ------------------------------------------------------ direct CR0诊断CDC
    // 该诊断直接走目标 PHY 的寄存器空间 CA，不占 BACK TX/RX 环，
    // 因此 CR0 读对不能单独证明 CPU/GPU 事务环或显存数据路径正确。
    // CPU写toggle提交一次“指定die读CR0”。PHY域把请求保持到目标PHY空闲，
    // 完成后锁存16位原始样本并反转done toggle；返回数据在toggle穿过CDC期间
    // 始终保持不变，因此CPU可在检测到完成后安全取样。
    reg diagReqToggleCpu;
    reg diagDieCpu;
    reg diagBusyCpu;
    reg [15:0] diagResultCpu;
    reg [47:0] diagTraceCpu;
    reg diagDoneMetaCpu, diagDoneSyncCpu, diagDoneSeenCpu;

    reg diagReqMetaPhy, diagReqSyncPhy, diagReqSeenPhy;
    reg diagDieMetaPhy, diagDieSyncPhy;
    reg diagPendingPhy, diagPendingDiePhy;
    reg [15:0] diagResultPhy;
    reg [47:0] diagTracePhy;
    reg diagDoneTogglePhy;

    wire phyDiagValid0 = diagPendingPhy && !diagPendingDiePhy;
    wire phyDiagValid1 = diagPendingPhy && diagPendingDiePhy;
    wire phyDiagAccept = (phyDiagValid0 && phyDiagReady0) ||
                         (phyDiagValid1 && phyDiagReady1);

    always @(posedge phy_clk) begin
        if (!phyReset_n) begin
            diagReqMetaPhy <= 1'b0;
            diagReqSyncPhy <= 1'b0;
            diagReqSeenPhy <= 1'b0;
            diagDieMetaPhy <= 1'b0;
            diagDieSyncPhy <= 1'b0;
            diagPendingPhy <= 1'b0;
            diagPendingDiePhy <= 1'b0;
            diagResultPhy <= 16'd0;
            diagTracePhy <= 48'd0;
            diagDoneTogglePhy <= 1'b0;
        end else begin
            diagReqMetaPhy <= diagReqToggleCpu;
            diagReqSyncPhy <= diagReqMetaPhy;
            diagDieMetaPhy <= diagDieCpu;
            diagDieSyncPhy <= diagDieMetaPhy;

            if (diagReqSyncPhy != diagReqSeenPhy) begin
                diagReqSeenPhy <= diagReqSyncPhy;
                diagPendingPhy <= 1'b1;
                diagPendingDiePhy <= diagDieSyncPhy;
            end else if (phyDiagAccept) begin
                diagPendingPhy <= 1'b0;
            end

            if (phyDiagDone0) begin
                diagResultPhy <= phyDiagData0;
                diagTracePhy <= phyDiagTrace0;
                diagDoneTogglePhy <= ~diagDoneTogglePhy;
            end else if (phyDiagDone1) begin
                diagResultPhy <= phyDiagData1;
                diagTracePhy <= phyDiagTrace1;
                diagDoneTogglePhy <= ~diagDoneTogglePhy;
            end
        end
    end

    psramSwitcher switcher (
        .clk(phy_clk), .reset_n(phyReset_n),
        .back_cmd_valid(backCmdValid), .back_cmd_ready(backCmdReady),
        .back_cmd_write(backCmdWrite), .back_cmd_addr(backCmdAddr),
        .back_cmd_words(backCmdWords), .back_w_data(backWdata),
        .back_w_mask(backWmask), .back_w_take(backWtake),
        .back_r_data(backRdata), .back_r_valid(backRvalid),
        .back_r_last(backRlast), .back_done(backDone),
        .back_abort(backAbort), .back_quiescent(backQuiescent),
        .back_producer_busy(gpu_job_busy),
        .back_accept_enable(backAcceptEnable),
        .hdmi_cmd_valid(hdmi_cmd_valid), .hdmi_cmd_ready(hdmi_cmd_ready),
        .hdmi_cmd_addr(hdmi_cmd_addr), .hdmi_cmd_words(hdmi_cmd_words),
        .hdmi_r_data(hdmi_r_data), .hdmi_r_valid(hdmi_r_valid),
        .hdmi_r_last(hdmi_r_last), .hdmi_done(hdmi_done),
        .swap_request_pulse(swapReqPulsePhy),
        .frame_done_pulse(frameDonePulsePhy),
        .swap_request_hdmi(frame_swap_request),
        .swap_pending(switchSwapPending),
        .swap_done_toggle(switchSwapDoneToggle),
        .swap_count(switchSwapCount), .front_die(switchFrontDie),
        .back_die(switchBackDie), .any_busy(switchBusy),
        .back_active(switchBackActive), .hdmi_active(switchHdmiActive),
        .phy0_cmd_valid(switchCmdValid0), .phy0_cmd_ready(switchCmdReady0),
        .phy0_cmd_wr(switchWr0), .phy0_cmd_addr(switchAddr0),
        .phy0_cmd_words(switchWords0), .phy0_w_data(phyDin0),
        .phy0_w_mask(phyMask0), .phy0_w_take(phyWTake0),
        .phy0_r_data(phyDout0), .phy0_r_valid(phyRvalid0),
        .phy0_r_last(phyRlast0), .phy0_busy(switchPipeBusy0),
        .phy0_done(phyDone0), .phy0_init_done(bothPhyReady),
        .phy1_cmd_valid(switchCmdValid1), .phy1_cmd_ready(switchCmdReady1),
        .phy1_cmd_wr(switchWr1), .phy1_cmd_addr(switchAddr1),
        .phy1_cmd_words(switchWords1), .phy1_w_data(phyDin1),
        .phy1_w_mask(phyMask1), .phy1_w_take(phyWTake1),
        .phy1_r_data(phyDout1), .phy1_r_valid(phyRvalid1),
        .phy1_r_last(phyRlast1), .phy1_busy(switchPipeBusy1),
        .phy1_done(phyDone1), .phy1_init_done(bothPhyReady)
    );

    // 每颗 die 的命令先由一项管线寄存，再等待对应 PHY cmd_ready。
    // Switcher 的 back_cmd_ready/hdmi_cmd_ready 因而只代表管线收下，
    // 真正的物理 CA 要在管线 out_valid && PHY ready 后才开始。
    psramCommandPipe commandPipe0 (
        .clk(phy_clk), .reset_n(phyIoReset_n), .abort(backAbort),
        .in_valid(switchCmdValid0), .in_ready(switchCmdReady0),
        .in_write(switchWr0), .in_addr(switchAddr0),
        .in_words(switchWords0), .pipe_busy(switchPipeBusy0),
        .out_valid(phyCmdValid0), .out_ready(phyCmdReady0),
        .out_write(phyWr0), .out_addr(phyAddr0), .out_words(phyWords0)
    );

    psramCommandPipe commandPipe1 (
        .clk(phy_clk), .reset_n(phyIoReset_n), .abort(backAbort),
        .in_valid(switchCmdValid1), .in_ready(switchCmdReady1),
        .in_write(switchWr1), .in_addr(switchAddr1),
        .in_words(switchWords1), .pipe_busy(switchPipeBusy1),
        .out_valid(phyCmdValid1), .out_ready(phyCmdReady1),
        .out_write(phyWr1), .out_addr(phyAddr1), .out_words(phyWords1)
    );

    psramPhy #(
        .FREQ_HZ(PHY_FREQ_HZ), .LATENCY(LATENCY), .DIE_INDEX(0)
    ) phy0 (
        .clk(phy_clk), .clk_p(clk_p), .reset_n(phyIoReset_n),
        .cmd_valid(phyCmdValid0), .cmd_ready(phyCmdReady0),
        .cmd_write(phyWr0), .cmd_addr(phyAddr0), .cmd_words(phyWords0),
        .read_tap(timingTapsSyncPhy[3:0]),
        .write_tap(timingTapsSyncPhy[7:4]),
        .diag_cr0_valid(phyDiagValid0), .diag_cr0_ready(phyDiagReady0),
        .diag_cr0_data(phyDiagData0), .diag_cr0_done(phyDiagDone0),
        .diag_rwds_trace(phyDiagTrace0),
        .w_data(phyDin0), .w_mask(phyMask0), .w_take(phyWTake0),
        .r_data(phyDout0), .r_valid(phyRvalid0), .r_last(phyRlast0),
        .busy(phyBusy0), .done(phyDone0), .initDone(phyInitDone0),
        .O_psram_ck(O_psram_ck[0]), .O_psram_ck_n(O_psram_ck_n[0]),
        .O_psram_cs_n(O_psram_cs_n[0]),
        .O_psram_reset_n(O_psram_reset_n[0]),
        .IO_psram_rwds(IO_psram_rwds[0]), .IO_psram_dq(IO_psram_dq[7:0])
    );

    psramPhy #(
        .FREQ_HZ(PHY_FREQ_HZ), .LATENCY(LATENCY), .DIE_INDEX(1)
    ) phy1 (
        .clk(phy_clk), .clk_p(clk_p), .reset_n(phyIoReset_n),
        .cmd_valid(phyCmdValid1), .cmd_ready(phyCmdReady1),
        .cmd_write(phyWr1), .cmd_addr(phyAddr1), .cmd_words(phyWords1),
        .read_tap(timingTapsSyncPhy[3:0]),
        .write_tap(timingTapsSyncPhy[7:4]),
        .diag_cr0_valid(phyDiagValid1), .diag_cr0_ready(phyDiagReady1),
        .diag_cr0_data(phyDiagData1), .diag_cr0_done(phyDiagDone1),
        .diag_rwds_trace(phyDiagTrace1),
        .w_data(phyDin1), .w_mask(phyMask1), .w_take(phyWTake1),
        .r_data(phyDout1), .r_valid(phyRvalid1), .r_last(phyRlast1),
        .busy(phyBusy1), .done(phyDone1), .initDone(phyInitDone1),
        .O_psram_ck(O_psram_ck[1]), .O_psram_ck_n(O_psram_ck_n[1]),
        .O_psram_cs_n(O_psram_cs_n[1]),
        .O_psram_reset_n(O_psram_reset_n[1]),
        .IO_psram_rwds(IO_psram_rwds[1]), .IO_psram_dq(IO_psram_dq[15:8])
    );

    // ------------------------------------------------------------ diagnostics
    reg init0MetaCpu, init0SyncCpu;
    reg init1MetaCpu, init1SyncCpu;
    reg busyMetaCpu, busySyncCpu;
    reg pendingMetaCpu, pendingSyncCpu;
    reg armedMetaCpu, armedSyncCpu;
    reg armedStatusPhy;
    reg frontMetaCpu, frontSyncCpu;
    reg backMetaCpu, backSyncCpu;
    reg gpuMetaCpu, gpuSyncCpu;
    reg hdmiMetaCpu, hdmiSyncCpu;
    reg swapDoneMetaCpu, swapDoneSyncCpu, swapDoneSeenCpu;
    reg [15:0] swapCountCpu;
    wire initDoneCpu = init0SyncCpu && init1SyncCpu;
    wire phyBusyAny = switchBusy || backFabricBusy;

    // frame_swap_request由BACK环排空状态组合得到，先在PHY域
    // 寄存一拍，再进CPU域两级同步。这只影响状态显示，不改变
    // HDMI交换握手，同时切断了入口状态机到CPU同步器的跨域长路径。
    always @(posedge phy_clk) begin
        if (!phyReset_n)
            armedStatusPhy <= 1'b0;
        else
            armedStatusPhy <= frame_swap_request;
    end

    always @(posedge clk) begin
        if (!reset_n) begin
            init0MetaCpu <= 1'b0; init0SyncCpu <= 1'b0;
            init1MetaCpu <= 1'b0; init1SyncCpu <= 1'b0;
            busyMetaCpu <= 1'b1; busySyncCpu <= 1'b1;
            pendingMetaCpu <= 1'b0; pendingSyncCpu <= 1'b0;
            armedMetaCpu <= 1'b0; armedSyncCpu <= 1'b0;
            frontMetaCpu <= 1'b1; frontSyncCpu <= 1'b1;
            backMetaCpu <= 1'b0; backSyncCpu <= 1'b0;
            gpuMetaCpu <= 1'b0; gpuSyncCpu <= 1'b0;
            hdmiMetaCpu <= 1'b0; hdmiSyncCpu <= 1'b0;
            swapDoneMetaCpu <= 1'b0;
            swapDoneSyncCpu <= 1'b0;
            swapDoneSeenCpu <= 1'b0;
            swapCountCpu <= 16'd0;
        end else begin
            init0MetaCpu <= phyInitDone0; init0SyncCpu <= init0MetaCpu;
            init1MetaCpu <= phyInitDone1; init1SyncCpu <= init1MetaCpu;
            busyMetaCpu <= phyBusyAny; busySyncCpu <= busyMetaCpu;
            pendingMetaCpu <= switchSwapPending; pendingSyncCpu <= pendingMetaCpu;
            armedMetaCpu <= armedStatusPhy; armedSyncCpu <= armedMetaCpu;
            frontMetaCpu <= switchFrontDie; frontSyncCpu <= frontMetaCpu;
            backMetaCpu <= switchBackDie; backSyncCpu <= backMetaCpu;
            gpuMetaCpu <= gpu_job_busy; gpuSyncCpu <= gpuMetaCpu;
            hdmiMetaCpu <= switchHdmiActive; hdmiSyncCpu <= hdmiMetaCpu;
            swapDoneMetaCpu <= switchSwapDoneToggle;
            swapDoneSyncCpu <= swapDoneMetaCpu;
            if (swapDoneSyncCpu != swapDoneSeenCpu) begin
                swapDoneSeenCpu <= swapDoneSyncCpu;
                swapCountCpu <= swapCountCpu + 16'd1;
            end
        end
    end

    // ------------------------------------------------------ HDMI/PSRAM MMIO
    // cfg 字偏移：0 兼容 tap、1 状态、2 CR0 诊断请求/忙、3 HPSA
    // 魔数、4 CR0 结果、5 时钟相位、6 重新初始化、7 HDMI 使能、
    // 8/9 RWDS 采样轨迹、10 轨迹协议魔数。诊断结果由 done toggle
    // 锁存到 CPU 域；读到 0xDEAD 应优先检查物理读响应与相位。
    always @(posedge clk) begin
        if (!reset_n) begin
            cfg_ready <= 1'b0;
            hdmi_enable <= 1'b0;
            timingTapsCpu <= 8'h70;
            diagReqToggleCpu <= 1'b0;
            diagDieCpu <= 1'b0;
            diagBusyCpu <= 1'b0;
            diagResultCpu <= 16'd0;
            diagTraceCpu <= 48'd0;
            diagDoneMetaCpu <= 1'b0;
            diagDoneSyncCpu <= 1'b0;
            diagDoneSeenCpu <= 1'b0;
            ckPhaseCpu <= 4'd5;
            phaseReinitToggleCpu <= 1'b0;
        end else begin
            cfg_ready <= cfg_valid;
            diagDoneMetaCpu <= diagDoneTogglePhy;
            diagDoneSyncCpu <= diagDoneMetaCpu;
            if (diagDoneSyncCpu != diagDoneSeenCpu) begin
                diagDoneSeenCpu <= diagDoneSyncCpu;
                diagResultCpu <= diagResultPhy;
                diagTraceCpu <= diagTracePhy;
                diagBusyCpu <= 1'b0;
            end
            if (cfg_valid && !cfg_ready && cfg_wstrb[0] &&
                cfg_addr[5:2] == 4'd0)
                timingTapsCpu <= cfg_wdata[7:0];
            if (cfg_valid && !cfg_ready && cfg_wstrb[0] &&
                cfg_addr[5:2] == 4'd5)
                ckPhaseCpu <= cfg_wdata[3:0];
            if (cfg_valid && !cfg_ready && cfg_wstrb[0] &&
                cfg_addr[5:2] == 4'd6 && cfg_wdata[0])
                phaseReinitToggleCpu <= ~phaseReinitToggleCpu;
            if (cfg_valid && !cfg_ready && cfg_wstrb[0] &&
                cfg_addr[5:2] == 4'd2 && cfg_wdata[0] && !diagBusyCpu) begin
                diagDieCpu <= cfg_wdata[1];
                diagReqToggleCpu <= ~diagReqToggleCpu;
                diagBusyCpu <= 1'b1;
            end
            if (cfg_valid && !cfg_ready && cfg_wstrb[0] &&
                cfg_addr[5:2] == 4'd7)
                hdmi_enable <= cfg_wdata[0];
        end
    end

    always @* begin
        case (cfg_addr[5:2])
            4'd0: cfg_rdata = {24'd0, timingTapsCpu};
            4'd1: cfg_rdata = {26'd0, hdmiSyncCpu, gpuSyncCpu,
                               init1SyncCpu, init0SyncCpu,
                               busySyncCpu, initDoneCpu};
            4'd2: cfg_rdata = {30'd0, diagDieCpu, diagBusyCpu};
            4'd3: cfg_rdata = 32'h4850_5341; // "HPSA"，恢复RWDS读选通PHY
            4'd4: cfg_rdata = {16'd0, diagResultCpu};
            4'd5: cfg_rdata = {28'd0, ckPhaseCpu};
            4'd6: cfg_rdata = 32'd0;
            4'd7: cfg_rdata = {31'd0, hdmi_enable};
            4'd8: cfg_rdata = diagTraceCpu[31:0];
            4'd9: cfg_rdata = {16'd0, diagTraceCpu[47:32]};
            4'd10: cfg_rdata = 32'h5257_4431; // "RWD1" trace protocol
            default: cfg_rdata = 32'd0;
        endcase
    end

    // ---------------------------------------------------------- swap MMIO
    // swapcfg 字偏移 0 为 SWP1 魔数，1 为计数/状态，2 写入交换请求
    // 或软帧末。请求被寄存并不立即翻转 die，实际完成由状态/计数反映。
    always @(posedge clk) begin
        if (!reset_n) begin
            swapcfg_ready <= 1'b0;
            swapReqToggleCpu <= 1'b0;
            softFrameToggleCpu <= 1'b0;
        end else begin
            swapcfg_ready <= swapcfg_valid;
            if (swapcfg_valid && !swapcfg_ready && swapcfg_wstrb[0] &&
                swapcfg_addr[5:2] == 4'd2) begin
                if (swapcfg_wdata[0])
                    swapReqToggleCpu <= ~swapReqToggleCpu;
                if (swapcfg_wdata[1])
                    softFrameToggleCpu <= ~softFrameToggleCpu;
            end
        end
    end

    always @* begin
        case (swapcfg_addr[5:2])
            4'd0: swapcfg_rdata = 32'h5357_5031; // "SWP1"
            4'd1: swapcfg_rdata = {swapCountCpu, 12'd0, armedSyncCpu,
                                    backSyncCpu, frontSyncCpu, pendingSyncCpu};
            default: swapcfg_rdata = 32'd0;
        endcase
    end

    wire unused = &{1'b0, switchBackActive, switchSwapCount, phyBusy0,
                    phyBusy1, txLevel, rxLevel, fabricOverflow, fabricTimeout};
endmodule

// Switcher/PHY边界的一项命令缓冲，切断长组合ready路径。流数据仍直连，命令
// 被PHY接受后，Switcher自己的active状态会把该die锁到done。
// in_valid && in_ready 只把命令装进 pending；out_valid && out_ready
// 才是 PHY 接收。流数据不在这里缓存，BACK 写侧另由 Switcher 三项 FIFO
// 缓冲，FRONT HDMI 只读无需写数据通道。
module psramCommandPipe (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        abort,
    input  wire        in_valid,
    output wire        in_ready,
    input  wire        in_write,
    input  wire [21:0] in_addr,
    input  wire [ 6:0] in_words,
    output wire        pipe_busy,
    output wire        out_valid,
    input  wire        out_ready,
    output reg         out_write,
    output reg  [21:0] out_addr,
    output reg  [ 6:0] out_words
);
    reg pending;
    assign in_ready = !pending;
    assign pipe_busy = pending;
    assign out_valid = pending;

    always @(posedge clk) begin
        if (!reset_n) begin
            pending <= 1'b0;
            out_write <= 1'b0;
            out_addr <= 22'd0;
            out_words <= 7'd1;
        end else begin
            if ((pending && out_ready) || abort)
                pending <= 1'b0;
            if (in_valid && in_ready && !abort) begin
                pending <= 1'b1;
                out_write <= in_write;
                out_addr <= in_addr;
                out_words <= in_words;
            end
        end
    end
endmodule

`default_nettype wire
