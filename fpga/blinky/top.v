// Toolchain check for the Tang Nano 20K: walks one lit LED along the six on
// the board, and sends "md-tang-hd blinky NN" (a hex count) over USB serial
// at each step, so that it can be checked from the PC too.
module top (
    input        clk,      // 27 MHz crystal
    output [5:0] led,      // active low
    output       uart_tx
);
    reg [22:0] div = 0;    // about 3.2 steps a second
    reg [5:0]  l   = 6'b111110;
    reg [7:0]  count = 0;
    wire step = &div;

    always @(posedge clk) begin
        div <= div + 1'b1;
        if (step) begin
            l     <= {l[4:0], l[5]};
            count <= count + 1'b1;
        end
    end
    assign led = l;

    function [7:0] hex(input [3:0] n);
        hex = n < 10 ? 8'h30 + n : 8'h37 + n;
    endfunction

    localparam LEN = 22;
    reg  [4:0] pos = LEN;
    reg  [7:0] ch;
    always @* case (pos)
        0: ch = "m";  1: ch = "d";  2: ch = "-";  3: ch = "t";  4: ch = "a";
        5: ch = "n";  6: ch = "g";  7: ch = "-";  8: ch = "h";  9: ch = "d";
        10: ch = " "; 11: ch = "b"; 12: ch = "l"; 13: ch = "i"; 14: ch = "n";
        15: ch = "k"; 16: ch = "y"; 17: ch = " ";
        18: ch = hex(count[7:4]);
        19: ch = hex(count[3:0]);
        20: ch = 8'h0d;
        default: ch = 8'h0a;
    endcase

    wire busy;
    wire send = pos != LEN && !busy;
    always @(posedge clk)
        if (step)      pos <= 0;
        else if (send) pos <= pos + 1'b1;

    uart_tx uart (.clk(clk), .data(ch), .send(send), .busy(busy), .tx(uart_tx));
endmodule
