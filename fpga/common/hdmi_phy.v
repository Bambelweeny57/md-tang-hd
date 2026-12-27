// Sends hdmi_tx's symbols over the Tang Nano 20K's HDMI connector, and makes
// the clocks: PLL 27 -> 135 MHz (VCO 540), divided by 5 for the 27 MHz pixel
// clock, so the two stay in phase. OSER10 sends on both edges: 270 Mbit/s.
module hdmi_phy (
    input        clk27,
    output       clk_pix,
    output       locked,
    input  [9:0] sym0, sym1, sym2,
    output       tmds_clk_p, tmds_clk_n,
    output [2:0] tmds_d_p, tmds_d_n
);
    wire clk_ser;
    rPLL #(
        .FCLKIN("27"), .DEVICE("GW2AR-18C"),
        .IDIV_SEL(0), .FBDIV_SEL(4), .ODIV_SEL(4)
    ) pll (
        .CLKIN(clk27), .CLKOUT(clk_ser), .LOCK(locked),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );
    CLKDIV #(.DIV_MODE("5")) div (
        .HCLKIN(clk_ser), .RESETN(locked), .CALIB(1'b0), .CLKOUT(clk_pix)
    );

    // Channel 3 is the clock: five ones, then five zeros per pixel
    wire [39:0] sym = {10'b0000011111, sym2, sym1, sym0};
    wire [3:0]  ser;
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : ch
            OSER10 #(.GSREN("false"), .LSREN("true")) oser (
                .Q(ser[i]),
                .D0(sym[10*i]),   .D1(sym[10*i+1]), .D2(sym[10*i+2]), .D3(sym[10*i+3]),
                .D4(sym[10*i+4]), .D5(sym[10*i+5]), .D6(sym[10*i+6]), .D7(sym[10*i+7]),
                .D8(sym[10*i+8]), .D9(sym[10*i+9]),
                .PCLK(clk_pix), .FCLK(clk_ser), .RESET(!locked)
            );
        end
        for (i = 0; i < 3; i = i + 1) begin : d
            TLVDS_OBUF obuf (.I(ser[i]), .O(tmds_d_p[i]), .OB(tmds_d_n[i]));
        end
    endgenerate
    TLVDS_OBUF obuf_clk (.I(ser[3]), .O(tmds_clk_p), .OB(tmds_clk_n));
endmodule
