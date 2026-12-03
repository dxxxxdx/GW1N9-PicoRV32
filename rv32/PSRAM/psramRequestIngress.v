`timescale 1ns / 1ps
`default_nettype none

`include "rv32/PSRAM/psramFrameFormat.vh"

// CPU/GPU 到请求环的唯一写入口。这里只处理同拍冲突和完整帧所有权，不改变
// 已提交帧的先后顺序。两方同时请求时轮转选择；一方获准后一直持有写入口，
// 直到描述符和全部载荷 commit，或者填写超时 abort。
// 注意三级“接收”含义不同：cpu/gpu_req_ready=描述符已存本地 pending；
// ring_reserve_valid/ready=取得 TX 空槽；ring_commit=整帧已写完可供执行。
// 上游不能把 req_ready 或 submit_done 当成 PSRAM 物理事务完成。
module psramRequestIngress #(
    parameter [15:0] FILL_TIMEOUT_CYCLES = 16'hffff
) (
    input  wire        clk,
    input  wire        reset_n,
    input  wire        accept_enable,

    input  wire        cpu_req_valid,
    output reg         cpu_req_ready,
    input  wire        cpu_req_write,
    input  wire [15:0] cpu_req_tag,
    input  wire [21:0] cpu_req_addr,
    input  wire [ 7:0] cpu_req_length,
    input  wire [15:0] cpu_req_flags,
    input  wire        cpu_w_valid,
    output wire        cpu_w_ready,
    input  wire [15:0] cpu_w_data,
    input  wire [ 1:0] cpu_w_mask,
    input  wire        cpu_w_last,
    output reg         cpu_submit_done,
    output reg         cpu_submit_error,

    input  wire        gpu_req_valid,
    output reg         gpu_req_ready,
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
    output reg         gpu_submit_done,
    output reg         gpu_submit_error,

    output wire        ring_reserve_valid,
    input  wire        ring_reserve_ready,
    output wire        ring_write_valid,
    output wire [ 6:0] ring_write_offset,
    output wire [17:0] ring_write_word,
    output reg         ring_commit,
    output reg         ring_abort,

    output wire        busy,
    output reg         overflow_sticky,
    input  wire        clear_errors
);
    // 状态顺序：选 pending/占槽 -> 逐字填写 8 字描述符 -> 流入载荷 ->
    // 刷掉最后一级缓存并提交；非法长度或填帧超时则放弃当前槽。
    // 该器件 CLS 已经比较紧张，紧凑编码比 one-hot 更容易布局。
    localparam [2:0] S_IDLE         = 3'd0,
                     S_HEADER       = 3'd1,
                     S_HEADER_WRITE = 3'd2,
                     S_DATA         = 3'd3,
                     S_DATA_FLUSH   = 3'd4,
                     S_ABORT        = 3'd5;

    reg [2:0] state;
    reg       ownerGpu;
    reg       lastGrantGpu;
    reg       frameWrite;
    reg [15:0] frameTag;
    reg [21:0] frameAddr;
    reg [ 7:0] frameLength;
    reg [15:0] frameFlags;
    reg [ 6:0] headerOffset;
    reg [ 6:0] dataIndex;
    reg [ 6:0] expectedWords;
    reg [15:0] fillWatchdog;
    reg        fillTimedOut;
    // CPU/GPU各自一根寄存后的ready。不再用ownerGpu组合选择
    // ready，避免“入口owner -> GPU状态机 -> 入口”的长反馈路径。
    reg        cpuDataReady;
    reg        gpuDataReady;
    reg [15:0] headerWordReg;
    reg [ 6:0] headerWriteOffset;
    reg [17:0] dataWordReg;
    reg [ 6:0] dataWriteOffset;
    reg        dataBuffered;

    // 每个生产者先进入一个单项描述符邮箱。跨模块 valid 只需要驱动这组
    // 本地寄存器；轮转、长度计算和 TX 环预留都在下一拍使用 pending 数据。
    reg cpuPending, gpuPending;
    reg cpuPendingWrite, gpuPendingWrite;
    reg [15:0] cpuPendingTag, gpuPendingTag;
    reg [21:0] cpuPendingAddr, gpuPendingAddr;
    reg [ 7:0] cpuPendingLength, gpuPendingLength;
    reg [15:0] cpuPendingFlags, gpuPendingFlags;

    wire captureCpu = accept_enable && !cpuPending && cpu_req_valid;
    wire captureGpu = accept_enable && !gpuPending && gpu_req_valid;
    // 上次授予 GPU 时优先 CPU，反之优先 GPU；只有双方都 pending 时
    // lastGrantGpu 才影响选择，避免持续同时请求时一方饿死。
    wire chooseGpu = gpuPending && (!cpuPending || !lastGrantGpu);
    wire chooseCpu = cpuPending && !chooseGpu;
    assign ring_reserve_valid = state == S_IDLE &&
                                (cpuPending || gpuPending);
    wire requestFire = ring_reserve_valid && ring_reserve_ready;

    // ready 由寄存器保持，进入载荷阶段后仍可连续每拍接收 16 bit 数据，同时切断
    // GPU 状态机 -> 入口状态译码 -> GPU 状态机的远距离组合控制链。
    assign cpu_w_ready = cpuDataReady;
    assign gpu_w_ready = gpuDataReady;
    // S_DATA本身就表示当前owner可被连续接收。内部fire不再
    // 引用ready输出寄存，否则综合后会出现ready/Q -> ready/CE
    // 的组合自反馈。源端仍只在看到ready后才会拉高valid。
    wire selectedWvalid = ownerGpu ? gpu_w_valid : cpu_w_valid;
    wire dataFire = state == S_DATA && selectedWvalid;
    wire [15:0] selectedWdata = ownerGpu ? gpu_w_data : cpu_w_data;
    wire [1:0] selectedWmask = ownerGpu ? gpu_w_mask : cpu_w_mask;

    // 载荷先收进本地一级流水，下一拍再写远端 TX BSRAM。连续流时旧的
    // 18 bit 数据写 RAM、新的 18 bit 数据入寄存器可在同拍发生。
    assign ring_write_valid = state == S_HEADER_WRITE || dataBuffered;
    assign ring_write_offset = state == S_HEADER_WRITE ? headerWriteOffset :
                                                         dataWriteOffset;

    reg [15:0] headerWord;
    always @* begin
        case (headerOffset)
            `PSRAM_REQ_WORD_TYPE:
                headerWord = 16'h5110 | {14'd0, ownerGpu, frameWrite};
            `PSRAM_REQ_WORD_TAG:     headerWord = frameTag;
            `PSRAM_REQ_WORD_ADDR_LO: headerWord = frameAddr[15:0];
            `PSRAM_REQ_WORD_ADDR_HI: headerWord = {10'd0, frameAddr[21:16]};
            `PSRAM_REQ_WORD_LENGTH:  headerWord = {8'd0, frameLength};
            `PSRAM_REQ_WORD_FLAGS:   headerWord = frameFlags;
            default:                 headerWord = 16'd0;
        endcase
    end
    assign ring_write_word = state == S_HEADER_WRITE ?
                             {2'b00, headerWordReg} :
                                                       dataWordReg;

    assign busy = state != S_IDLE || cpuPending || gpuPending;

    wire [8:0] selectedSpanBytes =
        {1'b0, chooseGpu ? gpuPendingLength : cpuPendingLength} +
        (chooseGpu ? gpuPendingAddr[0] : cpuPendingAddr[0]);
    // 奇字节地址可能多触及一组 16 bit 数据，例如 128 字节需 65 组。
    // 长度只以描述符为准；上游的 w_last 目前仅用于接口兼容/波形观察。
    wire [8:0] selectedWordCount = (selectedSpanBytes + 9'd1) >> 1;
    wire selectedLengthValid =
        (chooseGpu ? gpuPendingLength : cpuPendingLength) != 8'd0 &&
        (chooseGpu ? gpuPendingLength : cpuPendingLength) <=
            `PSRAM_FRAME_MAX_BYTES && selectedWordCount <= 9'd65;

    always @(posedge clk) begin
        ring_commit <= 1'b0;
        ring_abort <= 1'b0;
        cpu_submit_done <= 1'b0;
        cpu_submit_error <= 1'b0;
        gpu_submit_done <= 1'b0;
        gpu_submit_error <= 1'b0;
        cpu_req_ready <= 1'b0;
        gpu_req_ready <= 1'b0;

        if (!reset_n) begin
            state <= S_IDLE;
            ownerGpu <= 1'b0;
            lastGrantGpu <= 1'b1;
            frameWrite <= 1'b0;
            frameTag <= 16'd0;
            frameAddr <= 22'd0;
            frameLength <= 8'd0;
            frameFlags <= 16'd0;
            headerOffset <= 7'd0;
            dataIndex <= 7'd0;
            expectedWords <= 7'd0;
            fillWatchdog <= 16'd0;
            fillTimedOut <= 1'b0;
            cpuDataReady <= 1'b0;
            gpuDataReady <= 1'b0;
            headerWordReg <= 16'd0;
            headerWriteOffset <= 7'd0;
            dataWordReg <= 18'd0;
            dataWriteOffset <= 7'd0;
            dataBuffered <= 1'b0;
            overflow_sticky <= 1'b0;
            cpu_req_ready <= 1'b0;
            gpu_req_ready <= 1'b0;
            cpuPending <= 1'b0;
            gpuPending <= 1'b0;
            cpuPendingWrite <= 1'b0;
            gpuPendingWrite <= 1'b0;
            cpuPendingTag <= 16'd0;
            gpuPendingTag <= 16'd0;
            cpuPendingAddr <= 22'd0;
            gpuPendingAddr <= 22'd0;
            cpuPendingLength <= 8'd0;
            gpuPendingLength <= 8'd0;
            cpuPendingFlags <= 16'd0;
            gpuPendingFlags <= 16'd0;
        end else begin
            if (clear_errors)
                overflow_sticky <= 1'b0;

            if (captureCpu) begin
                // ready 是已拍入本地单项邮箱的脉冲；此时尚未分配 TX 槽。
                cpuPending <= 1'b1;
                cpuPendingWrite <= cpu_req_write;
                cpuPendingTag <= cpu_req_tag;
                cpuPendingAddr <= cpu_req_addr;
                cpuPendingLength <= cpu_req_length;
                cpuPendingFlags <= cpu_req_flags;
                cpu_req_ready <= 1'b1;
            end
            if (captureGpu) begin
                gpuPending <= 1'b1;
                gpuPendingWrite <= gpu_req_write;
                gpuPendingTag <= gpu_req_tag;
                gpuPendingAddr <= gpu_req_addr;
                gpuPendingLength <= gpu_req_length;
                gpuPendingFlags <= gpu_req_flags;
                gpu_req_ready <= 1'b1;
            end

            // 入口关闭时只记录尚未进入邮箱的新尝试；已经收到 ready 的 pending
            // 描述符属于已接受事务，会继续排空而不是当成溢出删除。
            if (!accept_enable && ((!cpuPending && cpu_req_valid) ||
                                   (!gpuPending && gpu_req_valid)))
                overflow_sticky <= 1'b1;

            // 这是整帧载荷的总填写时限，而不是两次 16 bit 数据之间的
            // 空闲时限。正常请求最多 65 组，默认 65535 拍留有很大余量。
            // 计数器只依赖本地状态，不再被远端 w_valid 每拍清零。
            if (state != S_DATA) begin
                fillWatchdog <= 16'd0;
                fillTimedOut <= 1'b0;
            end else if (!fillTimedOut) begin
                if (fillWatchdog == FILL_TIMEOUT_CYCLES)
                    fillTimedOut <= 1'b1;
                else
                    fillWatchdog <= fillWatchdog + 16'd1;
            end

            case (state)
                S_IDLE: begin
                    cpuDataReady <= 1'b0;
                    gpuDataReady <= 1'b0;
                    dataBuffered <= 1'b0;
                    if (requestFire) begin
                        // 从本拍起 ownerGpu 锁定整帧，另一生产者最多只能
                        // 留在 pending 中等待，不能在头部和数据之间插队。
                        if (chooseGpu)
                            gpuPending <= 1'b0;
                        else
                            cpuPending <= 1'b0;
                        ownerGpu <= chooseGpu;
                        lastGrantGpu <= chooseGpu;
                        frameWrite <= chooseGpu ? gpuPendingWrite :
                                                  cpuPendingWrite;
                        frameTag <= chooseGpu ? gpuPendingTag : cpuPendingTag;
                        frameAddr <= chooseGpu ? gpuPendingAddr : cpuPendingAddr;
                        frameLength <= chooseGpu ? gpuPendingLength :
                                                  cpuPendingLength;
                        frameFlags <= chooseGpu ? gpuPendingFlags :
                                                 cpuPendingFlags;
                        expectedWords <= selectedWordCount[6:0];
                        headerOffset <= 7'd0;
                        dataIndex <= 7'd0;
                        state <= selectedLengthValid ? S_HEADER : S_ABORT;
                    end
                end

                S_HEADER: begin
                    fillWatchdog <= 16'd0;
                    // BSRAM 前加一级头部寄存器。每个头字占两拍，但一帧只有
                    // 8 个头字，换来的是 header mux 不再直达远端 RAM 数据口。
                    headerWordReg <= headerWord;
                    headerWriteOffset <= headerOffset;
                    state <= S_HEADER_WRITE;
                end

                S_HEADER_WRITE: begin
                    if (headerOffset == 7'd7) begin
                        if (frameWrite) begin
                            dataIndex <= 7'd0;
                            cpuDataReady <= !ownerGpu;
                            gpuDataReady <= ownerGpu;
                            dataBuffered <= 1'b0;
                            state <= S_DATA;
                        end else begin
                            // 读请求没有 TX 载荷，8 字头写完即可提交。
                            ring_commit <= 1'b1;
                            if (ownerGpu)
                                gpu_submit_done <= 1'b1;
                            else
                                cpu_submit_done <= 1'b1;
                            state <= S_IDLE;
                        end
                    end else begin
                        headerOffset <= headerOffset + 7'd1;
                        state <= S_HEADER;
                    end
                end

                S_DATA: begin
                    if (fillTimedOut) begin
                        cpuDataReady <= 1'b0;
                        gpuDataReady <= 1'b0;
                        dataBuffered <= 1'b0;
                        state <= S_ABORT;
                    end else if (dataFire) begin
                        dataWordReg <= {selectedWmask, selectedWdata};
                        dataWriteOffset <= `PSRAM_FRAME_DATA_OFFSET +
                                           dataIndex;
                        dataBuffered <= 1'b1;
                        // 描述符 length 是有效字节数的唯一权威。入口只在
                        // 收齐对应数量的 16 bit 载荷后提交；不让源端组合
                        // w_last 穿过入口形成 GPU -> TX 环 commit 长路径。
                        if (dataIndex == expectedWords - 7'd1) begin
                            cpuDataReady <= 1'b0;
                            gpuDataReady <= 1'b0;
                            state <= S_DATA_FLUSH;
                        end else begin
                            dataIndex <= dataIndex + 7'd1;
                        end
                    end else if (dataBuffered) begin
                        // RAM在本拍写走缓存，但源端没有补入新字。
                        dataBuffered <= 1'b0;
                    end
                end

                S_DATA_FLUSH: begin
                    // 最后一个缓存字在本拍写入BSRAM；commit寄存脉冲下一拍才
                    // 被TX环采样，因此不会让消费者看到尚未写完的槽位。
                    dataBuffered <= 1'b0;
                    ring_commit <= 1'b1;
                    if (ownerGpu)
                        gpu_submit_done <= 1'b1;
                    else
                        cpu_submit_done <= 1'b1;
                    state <= S_IDLE;
                end

                S_ABORT: begin
                    // ring_abort 不推进写指针，也不会把半帧暴露给执行器；
                    // 生产者另收到 submit_error，CPU 邮箱会形成错误回包。
                    cpuDataReady <= 1'b0;
                    gpuDataReady <= 1'b0;
                    dataBuffered <= 1'b0;
                    ring_abort <= 1'b1;
                    overflow_sticky <= 1'b1;
                    if (ownerGpu)
                        gpu_submit_error <= 1'b1;
                    else
                        cpu_submit_error <= 1'b1;
                    state <= S_IDLE;
                end

                default: begin
                    cpuDataReady <= 1'b0;
                    gpuDataReady <= 1'b0;
                    dataBuffered <= 1'b0;
                    state <= S_IDLE;
                end
            endcase
        end
    end

    // w_last 留在生产者接口上便于波形检查；硬件以 descriptor.length 定界，
    // 因而即使未来生产者的 last 生成方式变化，也不会破坏帧提交时序。
    wire unused = cpu_w_last ^ gpu_w_last;
endmodule

`default_nettype wire
