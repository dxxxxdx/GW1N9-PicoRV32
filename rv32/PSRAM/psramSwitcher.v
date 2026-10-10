`timescale 1ns / 1ps
`default_nettype none

// 两颗独立 x8 PSRAM die 的逻辑 FRONT/BACK 映射器。
//
// BACK 侧只有 psramBackFabric 的一根物理burst总线；本模块不知道 CPU、GPU、
// 队列和生产者身份。HDMI独占FRONT。交换请求先进入pending；若GPU作业仍在
// 生成后续burst，BACK入口保持开放，HDMI也继续刷新旧FRONT。生产者结束后封住
// BACK入口，等事务环排空才向HDMI武装交换；下一个帧边界再原子翻转front_die。
module psramSwitcher (
    input  wire        clk,
    input  wire        reset_n,

    input  wire        back_cmd_valid,
    output wire        back_cmd_ready,
    input  wire        back_cmd_write,
    input  wire [21:0] back_cmd_addr,
    input  wire [ 6:0] back_cmd_words,
    input  wire [15:0] back_w_data,
    input  wire [ 1:0] back_w_mask,
    output wire        back_w_take,
    output reg  [15:0] back_r_data,
    output reg         back_r_valid,
    output reg         back_r_last,
    output reg         back_done,
    input  wire        back_abort,
    input  wire        back_quiescent,
    input  wire        back_producer_busy,
    output wire        back_accept_enable,

    input  wire        hdmi_cmd_valid,
    output wire        hdmi_cmd_ready,
    input  wire [21:0] hdmi_cmd_addr,
    input  wire [ 6:0] hdmi_cmd_words,
    output reg  [15:0] hdmi_r_data,
    output reg         hdmi_r_valid,
    output reg         hdmi_r_last,
    output reg         hdmi_done,

    input  wire        swap_request_pulse,
    input  wire        frame_done_pulse,
    output wire        swap_request_hdmi,
    output reg         swap_pending,
    output reg         swap_done_toggle,
    output reg  [15:0] swap_count,
    output reg         front_die,
    output wire        back_die,

    output wire        any_busy,
    output wire        back_active,
    output wire        hdmi_active,

    output wire        phy0_cmd_valid,
    input  wire        phy0_cmd_ready,
    output wire        phy0_cmd_wr,
    output wire [21:0] phy0_cmd_addr,
    output wire [ 6:0] phy0_cmd_words,
    output wire [15:0] phy0_w_data,
    output wire [ 1:0] phy0_w_mask,
    input  wire        phy0_w_take,
    input  wire [15:0] phy0_r_data,
    input  wire        phy0_r_valid,
    input  wire        phy0_r_last,
    input  wire        phy0_busy,
    input  wire        phy0_done,
    input  wire        phy0_init_done,

    output wire        phy1_cmd_valid,
    input  wire        phy1_cmd_ready,
    output wire        phy1_cmd_wr,
    output wire [21:0] phy1_cmd_addr,
    output wire [ 6:0] phy1_cmd_words,
    output wire [15:0] phy1_w_data,
    output wire [ 1:0] phy1_w_mask,
    input  wire        phy1_w_take,
    input  wire [15:0] phy1_r_data,
    input  wire        phy1_r_valid,
    input  wire        phy1_r_last,
    input  wire        phy1_busy,
    input  wire        phy1_done,
    input  wire        phy1_init_done
);
    localparam [1:0] OWNER_NONE  = 2'd0,
                     OWNER_BACK  = 2'd1,
                     OWNER_FRONT = 2'd2;

    reg active0;
    reg active1;
    reg frontBusy;
    reg backBusy;
    reg [1:0] owner0;
    reg [1:0] owner1;
    reg frameBoundarySeen;

    // BACK 写流的近 PHY 弹性缓冲。事务执行器把一个 beat 放进这里时就收到
    // back_w_take；真正的 PHY w_take 只移动这三个本地寄存器，不再跨芯片
    // 布局区域反向控制执行器。三项足以覆盖同步控制延迟，物理流仍可每拍一字。
    reg [17:0] backWriteFifo0;
    reg [17:0] backWriteFifo1;
    reg [17:0] backWriteFifo2;
    reg [ 1:0] backWriteCount;
    reg [ 6:0] backWordsToBuffer;
    reg        backWriteStream;

    assign back_die = ~front_die;
    wire bothInitialized = phy0_init_done && phy1_init_done;
    wire swapRequested = swap_pending || swap_request_pulse;
    // GPU一条绘制作业会连续生成多张帧事务。pending期间必须允许这个作业把
    // 后续burst全部提交；GPU busy撤销后才封入口并排空已经接受的CPU/GPU帧。
    assign back_accept_enable = bothInitialized &&
                                (!swapRequested || back_producer_busy);
    // 只有BACK生产者结束且事务环已经排空，才通知HDMI在下一帧末停住。
    // 因而GPU很慢时显示端仍会持续读取旧FRONT，不会半帧停流。
    assign swap_request_hdmi = swapRequested && !back_producer_busy &&
                               back_quiescent;
    wire die0PipeFree = !phy0_busy && phy0_cmd_ready;
    wire die1PipeFree = !phy1_busy && phy1_cmd_ready;
    wire die0Drained = !active0 && die0PipeFree;
    wire die1Drained = !active1 && die1PipeFree;
    wire frontFree = !frontBusy &&
                     (front_die ? die1PipeFree : die0PipeFree);
    wire backFree = !backBusy &&
                    (front_die ? die0PipeFree : die1PipeFree);

    // 已提交BACK事务即使交换正在等待也必须被接收，否则队列和交换会互等。
    assign back_cmd_ready = bothInitialized && backFree;
    assign hdmi_cmd_ready = bothInitialized && !frameBoundarySeen && frontFree;

    wire backCmdValid = bothInitialized && back_cmd_valid;
    wire frontCmdValid = bothInitialized && !frameBoundarySeen && hdmi_cmd_valid;

    assign phy0_cmd_valid = front_die ? backCmdValid : frontCmdValid;
    assign phy0_cmd_wr = front_die ? back_cmd_write : 1'b0;
    assign phy0_cmd_addr = front_die ? back_cmd_addr : hdmi_cmd_addr;
    assign phy0_cmd_words = front_die ? back_cmd_words : hdmi_cmd_words;

    assign phy1_cmd_valid = front_die ? frontCmdValid : backCmdValid;
    assign phy1_cmd_wr = front_die ? 1'b0 : back_cmd_write;
    assign phy1_cmd_addr = front_die ? hdmi_cmd_addr : back_cmd_addr;
    assign phy1_cmd_words = front_die ? hdmi_cmd_words : back_cmd_words;

    wire backOwns0 = active0 && owner0 == OWNER_BACK;
    wire backOwns1 = active1 && owner1 == OWNER_BACK;
    wire frontOwns0 = active0 && owner0 == OWNER_FRONT;
    wire frontOwns1 = active1 && owner1 == OWNER_FRONT;

    assign phy0_w_data = backOwns0 ? backWriteFifo0[15:0] : 16'd0;
    assign phy0_w_mask = backOwns0 ? backWriteFifo0[17:16] : 2'b11;
    assign phy1_w_data = backOwns1 ? backWriteFifo0[15:0] : 16'd0;
    assign phy1_w_mask = backOwns1 ? backWriteFifo0[17:16] : 2'b11;

    wire backPhyTake = (backOwns0 && phy0_w_take) ||
                       (backOwns1 && phy1_w_take);
    wire backBufferTake = backWriteStream && backWordsToBuffer != 7'd0 &&
                          backWriteCount < 2'd3;
    assign back_w_take = backBufferTake;
    wire [15:0] backRdataRaw = backOwns0 ? phy0_r_data : phy1_r_data;
    wire backRvalidRaw = (backOwns0 && phy0_r_valid) ||
                         (backOwns1 && phy1_r_valid);
    wire backRlastRaw = (backOwns0 && phy0_r_last) ||
                        (backOwns1 && phy1_r_last);
    wire backDoneRaw = (backOwns0 && phy0_done) ||
                       (backOwns1 && phy1_done);

    wire [15:0] hdmiRdataRaw = frontOwns0 ? phy0_r_data : phy1_r_data;
    wire hdmiRvalidRaw = (frontOwns0 && phy0_r_valid) ||
                         (frontOwns1 && phy1_r_valid);
    wire hdmiRlastRaw = (frontOwns0 && phy0_r_last) ||
                        (frontOwns1 && phy1_r_last);
    wire hdmiDoneRaw = (frontOwns0 && phy0_done) ||
                       (frontOwns1 && phy1_done);

    assign back_active = backBusy || backOwns0 || backOwns1;
    assign hdmi_active = frontBusy || frontOwns0 || frontOwns1;
    assign any_busy = back_active || hdmi_active || phy0_busy || phy1_busy ||
                      swap_pending;

    wire newSwap = swap_request_pulse && !swap_pending;
    wire frameBoundaryNow = frame_done_pulse && swap_request_hdmi;
    wire canSwap = (frameBoundarySeen || frameBoundaryNow) &&
                   !back_producer_busy && back_quiescent &&
                   !frontBusy && !backBusy &&
                   die0Drained && die1Drained;

    always @(posedge clk) begin
        if (!reset_n) begin
            front_die <= 1'b1;
            swap_pending <= 1'b0;
            swap_done_toggle <= 1'b0;
            swap_count <= 16'd0;
            frameBoundarySeen <= 1'b0;
            active0 <= 1'b0;
            active1 <= 1'b0;
            frontBusy <= 1'b0;
            backBusy <= 1'b0;
            owner0 <= OWNER_NONE;
            owner1 <= OWNER_NONE;
            back_done <= 1'b0;
            back_r_data <= 16'd0;
            back_r_valid <= 1'b0;
            back_r_last <= 1'b0;
            hdmi_r_data <= 16'd0;
            hdmi_r_valid <= 1'b0;
            hdmi_r_last <= 1'b0;
            hdmi_done <= 1'b0;
            backWriteFifo0 <= 18'd0;
            backWriteFifo1 <= 18'd0;
            backWriteFifo2 <= 18'd0;
            backWriteCount <= 2'd0;
            backWordsToBuffer <= 7'd0;
            backWriteStream <= 1'b0;
        end else begin
            // 物理 done 先在 Switcher 边界寄存一拍，再送事务执行器。否则 PHY
            // 状态译码会穿过 owner 选择直接进入执行器状态机的下一状态逻辑。
            back_done <= backDoneRaw;
            back_r_data <= backRdataRaw;
            back_r_valid <= backRvalidRaw;
            back_r_last <= backRlastRaw;
            hdmi_r_data <= hdmiRdataRaw;
            hdmi_r_valid <= hdmiRvalidRaw;
            hdmi_r_last <= hdmiRlastRaw;
            hdmi_done <= hdmiDoneRaw;

            if (newSwap)
                swap_pending <= 1'b1;
            if (frameBoundaryNow)
                frameBoundarySeen <= 1'b1;

            if (phy0_cmd_valid && phy0_cmd_ready) begin
                active0 <= 1'b1;
                owner0 <= front_die ? OWNER_BACK : OWNER_FRONT;
            end
            if (phy1_cmd_valid && phy1_cmd_ready) begin
                active1 <= 1'b1;
                owner1 <= front_die ? OWNER_FRONT : OWNER_BACK;
            end

            if (back_cmd_valid && back_cmd_ready) begin
                backBusy <= 1'b1;
                backWriteCount <= 2'd0;
                if (back_cmd_write) begin
                    backWriteStream <= 1'b1;
                    backWordsToBuffer <= back_cmd_words;
                end else begin
                    backWriteStream <= 1'b0;
                    backWordsToBuffer <= 7'd0;
                end
            end else if (backDoneRaw || back_abort) begin
                backWriteStream <= 1'b0;
                backWordsToBuffer <= 7'd0;
                backWriteCount <= 2'd0;
            end else if (backWriteStream) begin
                case ({backBufferTake, backPhyTake})
                    2'b10: begin
                        if (backWriteCount == 2'd0)
                            backWriteFifo0 <= {back_w_mask, back_w_data};
                        else if (backWriteCount == 2'd1)
                            backWriteFifo1 <= {back_w_mask, back_w_data};
                        else
                            backWriteFifo2 <= {back_w_mask, back_w_data};
                        backWriteCount <= backWriteCount + 2'd1;
                    end
                    2'b01: begin
                        if (backWriteCount >= 2'd2)
                            backWriteFifo0 <= backWriteFifo1;
                        if (backWriteCount == 2'd3)
                            backWriteFifo1 <= backWriteFifo2;
                        backWriteCount <= backWriteCount - 2'd1;
                    end
                    2'b11: begin
                        if (backWriteCount == 2'd1) begin
                            backWriteFifo0 <= {back_w_mask, back_w_data};
                        end else if (backWriteCount == 2'd2) begin
                            backWriteFifo0 <= backWriteFifo1;
                            backWriteFifo1 <= {back_w_mask, back_w_data};
                        end else begin
                            backWriteFifo0 <= backWriteFifo1;
                            backWriteFifo1 <= backWriteFifo2;
                            backWriteFifo2 <= {back_w_mask, back_w_data};
                        end
                    end
                    default: begin end
                endcase
                if (backBufferTake)
                    backWordsToBuffer <= backWordsToBuffer - 7'd1;
            end
            if (hdmi_cmd_valid && hdmi_cmd_ready)
                frontBusy <= 1'b1;

            if (active0 && phy0_done) begin
                active0 <= 1'b0;
                owner0 <= OWNER_NONE;
            end
            if (active1 && phy1_done) begin
                active1 <= 1'b0;
                owner1 <= OWNER_NONE;
            end
            if (backDoneRaw || back_abort)
                backBusy <= 1'b0;
            if (hdmiDoneRaw)
                frontBusy <= 1'b0;

            if (back_abort) begin
                if (owner0 == OWNER_BACK) begin
                    active0 <= 1'b0;
                    owner0 <= OWNER_NONE;
                end
                if (owner1 == OWNER_BACK) begin
                    active1 <= 1'b0;
                    owner1 <= OWNER_NONE;
                end
            end

            if ((swap_pending || newSwap) && canSwap) begin
                front_die <= ~front_die;
                swap_pending <= 1'b0;
                frameBoundarySeen <= 1'b0;
                swap_done_toggle <= ~swap_done_toggle;
                swap_count <= swap_count + 16'd1;
            end
        end
    end
endmodule

`default_nettype wire
