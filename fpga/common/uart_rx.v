// Serial input, 8N1, DIV clocks a bit: got is high for a clock with each byte
module uart_rx #(
    parameter DIV = 27
) (
    input            clk,
    input            rx,
    output reg       got = 0,
    output reg [7:0] data = 0
);
    reg [2:0] in = 7;
    reg [9:0] cnt = 0;
    reg [3:0] left = 0;                                     // bits to come, with the stop bit
    always @(posedge clk) begin
        in  <= {in[1:0], rx};
        got <= 0;
        if (left == 0) begin
            cnt <= DIV + DIV / 2 - 2;                       // to the middle of the first bit
            if (!in[2]) left <= 9;
        end else if (cnt == 0) begin
            cnt  <= DIV - 1;
            left <= left - 1'b1;
            if (left == 1) got <= in[2];                    // a stop bit, or it was none
            else data <= {in[2], data[7:1]};
        end else cnt <= cnt - 1'b1;
    end
endmodule
