`timescale 1ns / 1ps
`default_nettype none

// Compare vendor rPLL model under the board-passing dynamic phase-5 settings,
// the broken static duty-13 setting, and the project's corrected static PLL.
// Measure both CK duty cycle and phase against the PHY clock.
module tb_psramPllDuty;
    GSR GSR (.GSRI(1'b1));
    reg clock50 = 1'b0;
    always #10 clock50 = ~clock50;
    wire static_ck, corrected_ck, dynamic_ck, project_ck;
    wire dynamic_phy_ck, project_phy_ck;
    wire static_lock, corrected_lock, dynamic_lock, project_lock;

    // Exercise the project's actual wrapper, not just copied PLL parameters.
    Gowin_rPLL projectPll (
        .clkout(project_phy_ck), .clkoutp(project_ck), .clkoutd(), .lock(project_lock),
        .clkin(clock50), .psda(4'd5)
    );

    rPLL #(
        .FCLKIN("50"), .IDIV_SEL(4), .FBDIV_SEL(7), .ODIV_SEL(8),
        .PSDA_SEL("0101"), .DUTYDA_SEL("1101"),
        .DYN_DA_EN("false"), .DYN_SDIV_SEL(2), .DEVICE("GW1NR-9C")
    ) staticPll (
        .CLKOUT(), .CLKOUTP(static_ck), .CLKOUTD(), .CLKOUTD3(),
        .LOCK(static_lock), .CLKIN(clock50), .CLKFB(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .DUTYDA(4'd13), .PSDA(4'd5), .FDLY(4'hf),
        .RESET(1'b0), .RESET_P(1'b0)
    );
    rPLL #(
        .FCLKIN("50"), .IDIV_SEL(4), .FBDIV_SEL(7), .ODIV_SEL(8),
        .PSDA_SEL("0101"), .DUTYDA_SEL("1000"),
        .DYN_DA_EN("false"), .DYN_SDIV_SEL(2), .DEVICE("GW1NR-9C")
    ) correctedStaticPll (
        .CLKOUT(), .CLKOUTP(corrected_ck), .CLKOUTD(), .CLKOUTD3(),
        .LOCK(corrected_lock), .CLKIN(clock50), .CLKFB(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .DUTYDA(4'd13), .PSDA(4'd5), .FDLY(4'hf),
        .RESET(1'b0), .RESET_P(1'b0)
    );
    rPLL #(
        .FCLKIN("50"), .IDIV_SEL(4), .FBDIV_SEL(7), .ODIV_SEL(8),
        .PSDA_SEL("0100"), .DUTYDA_SEL("1100"),
        .DYN_DA_EN("true"), .DYN_SDIV_SEL(2), .DEVICE("GW1NR-9C")
    ) dynamicPll (
        .CLKOUT(dynamic_phy_ck), .CLKOUTP(dynamic_ck), .CLKOUTD(), .CLKOUTD3(),
        .LOCK(dynamic_lock), .CLKIN(clock50), .CLKFB(1'b0),
        .FBDSEL(6'd0), .IDSEL(6'd0), .ODSEL(6'd0),
        .DUTYDA(4'd13), .PSDA(4'd5), .FDLY(4'hf),
        .RESET(1'b0), .RESET_P(1'b0)
    );

    realtime static_rise = 0.0;
    realtime static_fall = 0.0;
    realtime static_high = 0.0;
    realtime static_low = 0.0;
    realtime corrected_rise = 0.0;
    realtime corrected_fall = 0.0;
    realtime corrected_high = 0.0;
    realtime corrected_low = 0.0;
    realtime dynamic_rise = 0.0;
    realtime dynamic_fall = 0.0;
    realtime dynamic_high = 0.0;
    realtime dynamic_low = 0.0;
    realtime dynamic_phy_rise = 0.0;
    realtime dynamic_phase = 0.0;
    realtime project_rise = 0.0;
    realtime project_fall = 0.0;
    realtime project_high = 0.0;
    realtime project_low = 0.0;
    realtime project_phy_rise = 0.0;
    realtime project_phase = 0.0;
    integer static_cycles = 0;
    integer corrected_cycles = 0;
    integer dynamic_cycles = 0;
    integer project_cycles = 0;

    always @(posedge static_ck) if (static_lock) begin
        if (static_fall > 0.0)
            static_low = $realtime - static_fall;
        static_rise = $realtime;
        static_cycles = static_cycles + 1;
    end
    always @(negedge static_ck) if (static_lock && static_rise > 0.0) begin
        static_high = $realtime - static_rise;
        static_fall = $realtime;
    end
    always @(posedge corrected_ck) if (corrected_lock) begin
        if (corrected_fall > 0.0)
            corrected_low = $realtime - corrected_fall;
        corrected_rise = $realtime;
        corrected_cycles = corrected_cycles + 1;
    end
    always @(negedge corrected_ck) if (corrected_lock && corrected_rise > 0.0) begin
        corrected_high = $realtime - corrected_rise;
        corrected_fall = $realtime;
    end
    always @(posedge dynamic_phy_ck) if (dynamic_lock)
        dynamic_phy_rise = $realtime;
    always @(posedge dynamic_ck) if (dynamic_lock) begin
        if (dynamic_fall > 0.0)
            dynamic_low = $realtime - dynamic_fall;
        dynamic_rise = $realtime;
        if (dynamic_phy_rise > 0.0)
            dynamic_phase = $realtime - dynamic_phy_rise;
        dynamic_cycles = dynamic_cycles + 1;
    end
    always @(negedge dynamic_ck) if (dynamic_lock && dynamic_rise > 0.0) begin
        dynamic_high = $realtime - dynamic_rise;
        dynamic_fall = $realtime;
    end
    always @(posedge project_phy_ck) if (project_lock)
        project_phy_rise = $realtime;
    always @(posedge project_ck) if (project_lock) begin
        if (project_fall > 0.0)
            project_low = $realtime - project_fall;
        project_rise = $realtime;
        if (project_phy_rise > 0.0)
            project_phase = $realtime - project_phy_rise;
        project_cycles = project_cycles + 1;
    end
    always @(negedge project_ck) if (project_lock && project_rise > 0.0) begin
        project_high = $realtime - project_rise;
        project_fall = $realtime;
    end

    initial begin
        wait (static_cycles >= 20 && corrected_cycles >= 20 &&
              dynamic_cycles >= 20 && project_cycles >= 20);
        #1;
        $display("PLL static phase5:  high=%0.3f ns low=%0.3f ns",
                 static_high, static_low);
        $display("PLL corrected static: high=%0.3f ns low=%0.3f ns",
                 corrected_high, corrected_low);
        $display("PLL dynamic phase5: high=%0.3f ns low=%0.3f ns",
                 dynamic_high, dynamic_low);
        $display("PLL project wrapper: high=%0.3f ns low=%0.3f ns",
                 project_high, project_low);
        $display("PLL CK rise after PHY: dynamic=%0.3f ns project=%0.3f ns",
                 dynamic_phase, project_phase);
        // W955D8MBYA requires both CK pulse widths within 45..55% of tCK.
        // At 80 MHz (12.5 ns), each half must be at least 5.625 ns.
        if (static_low >= 5.625 ||
            corrected_high < 5.625 || corrected_low < 5.625 ||
            dynamic_high < 5.625 || dynamic_low < 5.625)
            $fatal(1, "PLL duty result differs from the CK violation/fix");
        if (project_high < 5.625 || project_low < 5.625)
            $fatal(1, "project wrapper violates PSRAM CK minimum pulse width");
        if (project_phase < dynamic_phase - 0.002 ||
            project_phase > dynamic_phase + 0.002)
            $fatal(1, "project CK phase differs from board-passing dynamic phase 5");
        $display("PASS: project CK meets pulse width; known-bad static CK does not");
        $finish;
    end

    initial begin
        #100000;
        $fatal(1, "PLL duty test timeout lock=%b/%b/%b/%b cycles=%0d/%0d/%0d/%0d",
               static_lock, corrected_lock, dynamic_lock, project_lock,
               static_cycles, corrected_cycles, dynamic_cycles, project_cycles);
    end
endmodule

`default_nettype wire
