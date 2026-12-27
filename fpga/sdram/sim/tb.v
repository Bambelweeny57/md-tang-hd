// The SDRAM test against a model of the chip that checks its timing (in clocks)
`timescale 1ns/1ps
module tb;
    reg clk = 0;
    always #4.63 clk = ~clk;
    wire sclk = ~clk;
    wire cke, cs_n, ras_n, cas_n, wen_n, tx;
    wire [10:0] a; wire [1:0] ba; wire [3:0] dqm; wire [31:0] dq; wire [3:0] phase;
    sdram_test #(.AW(10), .DIV(4), .POWERUP(21600), .SETTLE(4)) dut (
        .clk(clk), .phase(phase), .tx(tx), .cke(cke), .cs_n(cs_n), .ras_n(ras_n),
        .cas_n(cas_n), .wen_n(wen_n), .a(a), .ba(ba), .dqm(dqm), .dq(dq));

    reg [31:0] mem [0:(1<<21)-1];
    reg [10:0] row [0:3];
    reg [3:0]  open = 0;
    integer now = 0, act [0:3], busy_until = 0, last_ref = 0, refs = 0, fails = 0, i, rd = 0, wr = 0;
    reg modeset = 0;
    reg [31:0] p1, p2; reg v1 = 0, v2 = 0;
    assign #5.5 dq = v2 ? p2 : 32'bz;
    pullup pu [31:0] (dq);         // an undriven pin reads as something wrong, not x
    wire [20:0] ad = {row[ba], ba, a[7:0]};
    task bad(input [255:0] s); begin $display("TIMING %0s at %0d", s, now); fails = fails + 1; end endtask
    initial for (i = 0; i < 4; i = i + 1) act[i] = -100;
    always @(posedge sclk) begin
        now = now + 1;
        v2 <= v1; p2 <= p1; v1 <= 0;
        if ({ras_n, cas_n, wen_n} != 7 && now < busy_until) bad("command too soon");
        case ({ras_n, cas_n, wen_n})
            3'b011: begin
                if (open[ba]) bad("bank already open");
                if (now - act[ba] < 7) bad("tRC");
                if (!modeset) bad("no mode set");
                row[ba] = a; open[ba] = 1; act[ba] = now;
            end
            3'b101, 3'b100: begin
                if (!open[ba]) bad("bank closed");
                if (now - act[ba] < 2) bad("tRCD");
                if (!a[10]) bad("no auto-precharge");
                open[ba] = 0;
                if (wen_n) begin p1 <= mem[ad]; v1 <= 1; rd = rd + 1; end
                else begin
                    wr = wr + 1;
                    for (i = 0; i < 4; i = i + 1) if (!dqm[i]) mem[ad][8*i +: 8] = dq[8*i +: 8];
                end
                busy_until = now + 5;                     // tWR + tRP
            end
            3'b010: begin open = 0; busy_until = now + 2; end
            3'b001: begin
                if (open) bad("refresh with a row open");
                if (modeset && now - last_ref > 1684) bad("refresh late");
                last_ref = now; refs = refs + 1; busy_until = now + 7;
            end
            3'b000: begin
                if (refs < 8) bad("mode set before 8 refreshes");
                if (a !== 11'h220) bad("mode");
                modeset = 1; busy_until = now + 2;
            end
        endcase
    end
    // One phase is enough here: the model has only one
    initial begin
        wait (phase == 1);
        $display("reads %0d writes %0d refreshes %0d; errors early %0d late %0d; timing faults %0d",
                 rd, wr, refs, dut.err_e, dut.err_l, fails);
        if (rd == 1024 && wr == 2048 && fails == 0 && (dut.err_e == 0) != (dut.err_l == 0)) $display("PASS");
        else $display("FAIL");
        $finish;
    end
    initial begin #20000000 $display("FAIL: timeout"); $finish; end
endmodule
