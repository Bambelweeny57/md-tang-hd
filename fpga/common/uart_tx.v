// Serial output, 115200 baud 8N1 (DIV = clock / 115200): the board's USB chip passes it
// to the PC as a COM port. Put a byte on data and pulse send while not busy.
module uart_tx #(
    parameter DIV = 234            // 27 MHz / 115200
) (
    input       clk,
    input [7:0] data,
    input       send,
    output      busy,
    output      tx
);
    reg [9:0] cnt  = 0;
    reg [3:0] left = 0;
    reg [9:0] sh   = 10'h3ff;

    assign busy = left != 0;
    assign tx   = sh[0];

    always @(posedge clk) begin
        if (!busy) begin
            cnt <= 0;
            if (send) begin
                sh   <= {1'b1, data, 1'b0};
                left <= 10;
            end
        end else if (cnt == DIV - 1) begin
            cnt  <= 0;
            sh   <= {1'b1, sh[9:1]};
            left <= left - 1'b1;
        end else
            cnt <= cnt + 1'b1;
    end
endmodule
