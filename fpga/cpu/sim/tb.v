// The board's program in simulation, with the interrupts closer together.
// Prints what it sends, and the start of what the 68000 does.
`timescale 1ns/1ps
module rPLL #(parameter FCLKIN="", DEVICE="", IDIV_SEL=0, FBDIV_SEL=0, ODIV_SEL=0)
    (input CLKIN, output CLKOUT, output reg LOCK, output CLKOUTP, CLKOUTD, CLKOUTD3, input RESET, RESET_P, CLKFB,
     input [5:0] FBDSEL, IDSEL, ODSEL, input [3:0] PSDA, DUTYDA, FDLY);
    assign CLKOUT = CLKIN;
    initial begin LOCK = 0; #200 LOCK = 1; end
endmodule
module tb;
    reg clk = 0; always #9.26 clk = ~clk;
    wire tx; wire [5:0] led;
    top dut (.clk(clk), .led(led), .uart_tx(tx));
    integer n = 0, sent = 0;
    reg seen = 0;
    always @(posedge clk) begin
        seen <= dut.as;
        if (dut.as && !seen && n < 60 && $test$plusargs("trace")) begin
            n = n + 1;
            #100 $display("%0t %s %h %h", $time, dut.we ? "w" : "r", {dut.addr, 1'b0}, dut.we ? dut.dout : dut.q);
        end
        if (dut.send) begin $write("%c", dut.ch); sent = sent + 1; end
        if (dut.t == 400000) dut.t = 26999990;
        if (sent == 28 * 3) begin $display("(3 lines)"); $finish; end
    end
    initial #60000000 begin $display("(time is up) halted %b uw %h", dut.cpu.halted, dut.cpu.uw); $finish; end
endmodule
