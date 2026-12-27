// SDRAM check for the Tang Nano 20K: see sdram_test.v. The SDRAM's clock is the
// PLL's second output, whose phase is changed while running, 22.5 degrees a step.
`ifndef MHZ
`define MHZ 108
`endif
`ifndef FIXED
`define FIXED -1
`endif
module top (
    input         clk,             // 27 MHz crystal
    output [5:0]  led,             // the phase under test, active low
    output        uart_tx,
    output        O_sdram_clk, O_sdram_cke, O_sdram_cs_n,
    output        O_sdram_ras_n, O_sdram_cas_n, O_sdram_wen_n,
    output [10:0] O_sdram_addr,
    output [1:0]  O_sdram_ba,
    output [3:0]  O_sdram_dqm,
    inout  [31:0] IO_sdram_dq
);
    wire clk_ram, lock;
    wire [3:0] phase;
    rPLL #(
        .FCLKIN("27"), .DEVICE("GW2AR-18C"),
        .IDIV_SEL(0), .FBDIV_SEL(`MHZ / 27 - 1), .ODIV_SEL(864 / `MHZ),
        .DYN_DA_EN("true")
    ) pll (
        .CLKIN(clk), .CLKOUT(clk_ram), .CLKOUTP(O_sdram_clk), .LOCK(lock),
        .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(phase), .DUTYDA(phase + 4'd8), .FDLY(4'hf)
    );
    assign led = ~{lock, 1'b0, phase};

    sdram_test #(.DIV(`MHZ * 10000 / 1152), .FIXED(`FIXED)) test (
        .clk(clk_ram), .phase(phase), .tx(uart_tx),
        .cke(O_sdram_cke), .cs_n(O_sdram_cs_n), .ras_n(O_sdram_ras_n),
        .cas_n(O_sdram_cas_n), .wen_n(O_sdram_wen_n), .a(O_sdram_addr),
        .ba(O_sdram_ba), .dqm(O_sdram_dqm), .dq(IO_sdram_dq)
    );
endmodule
