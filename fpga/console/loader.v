// Puts a game into memory from the PC, over serial, and starts it (tools/play.py). A command is a letter
// and its numbers, highest byte first. Addresses and lengths are in bytes, and even:
//   W address:3 length:3 bytes...   write                          F address:3 length:3 value:1   fill
//   R address:3 length:3            read: sends the bytes          C 11 bytes                     the cartridge, for machine.v
//   S  stop, in reset               G  go, M  go to the menu       P pad1:1 pad2:1                buttons held: SACBRLDU
// Each is answered with K and a sum of 16 bits, of the bytes that W and R moved. The memory is only
// the loader's while the machine is stopped.
module loader #(
    parameter DIV = 27
) (
    input              clk,
    input              reset,
    input              rx,
    output             tx,
    output reg         stop = 0,
    output reg         go = 0,         // for a clock: start the game, or the menu
    output reg         go_menu = 0,
    output reg [87:0]  cart = 0,
    input              cart_we,        // the menu writes it too, a word at a time
    input      [15:0]  cart_d,
    input              say,            // and sends bytes
    input       [7:0]  say_d,
    output             say_busy,
    output reg [15:0]  pads = 0,
    output reg         mem_req = 0,
    output reg         mem_we = 0,
    output      [22:1] mem_a,
    output reg  [15:0] mem_d,
    input       [15:0] mem_q,
    input              mem_ack
);
    wire       got, busy;
    wire [7:0] b;
    uart_rx #(.DIV(DIV)) in (.clk(clk), .rx(rx), .got(got), .data(b));

    localparam [2:0] IDLE = 0, NUMBERS = 1, BYTES = 2, FILL = 3, READ = 4, ANSWER = 5;
    reg  [2:0]  state = IDLE;
    reg  [7:0]  what = 0;
    reg  [3:0]  need = 0;
    reg  [55:0] num = 0;                                    // {address, length, value}
    reg  [22:0] at = 0, len = 0;
    reg  [15:0] sum = 0;
    reg         half = 0;                                   // the second byte of a word
    reg  [1:0]  n = 0;
    reg         have = 0;
    reg         send = 0;
    reg  [7:0]  out;
    assign      mem_a = at[22:1];
    assign      say_busy = busy || send;
    wire [15:0] sum_b = {sum[14:0], sum[15]} + b;
    wire [7:0]  half_b = half ? mem_d[7:0] : mem_d[15:8];
    uart_tx #(.DIV(DIV)) line (.clk(clk), .data(out), .send(send), .busy(busy), .tx(tx));

    always @(posedge clk) begin
        send <= 0;
        {go, go_menu} <= 0;
        if (cart_we) cart <= {cart[71:0], cart_d};
        if (say) begin send <= 1; out <= say_d; end
        if (mem_req && mem_ack) begin
            mem_req <= 0;
            if (mem_we) at <= at + 2'd2;
            else begin mem_d <= mem_q; have <= 1; end
        end
        case (state)
            IDLE: if (got) begin
                what  <= b;
                sum   <= 0;
                half  <= 0;
                have  <= 0;
                n     <= 0;
                state <= NUMBERS;
                case (b)
                    "W", "R": need <= 6;
                    "F":      need <= 7;
                    "C":      need <= 11;
                    "P":      need <= 2;
                    "S", "G", "M": begin stop <= b == "S"; go <= b == "G"; go_menu <= b == "M"; state <= ANSWER; end
                    default:  state <= IDLE;
                endcase
            end
            NUMBERS: begin
                if (got) begin
                    num  <= {num[47:0], b};
                    need <= need - 1'b1;
                    if (what == "C") cart <= {cart[79:0], b};
                    if (what == "P") pads <= {pads[7:0], b};
                end
                if (need == 0) begin
                    {at, len} <= what == "F" ? {num[54:32], num[30:8]} : {num[46:24], num[22:0]};
                    if (what == "F") mem_d <= {num[7:0], num[7:0]};
                    mem_we <= what != "R";
                    state  <= what == "W" ? BYTES : what == "F" ? FILL : what == "R" ? READ : ANSWER;
                end
            end
            BYTES:
                if (len == 0) begin if (!mem_req) state <= ANSWER; end
                else if (got) begin
                    sum   <= sum_b;
                    len   <= len - 1'b1;
                    half  <= !half;
                    mem_d <= {mem_d[7:0], b};
                    if (half) mem_req <= 1;
                end
            FILL:
                if (!mem_req) begin
                    if (len == 0) state <= ANSWER;
                    else begin mem_req <= 1; len <= len - 2'd2; end
                end
            READ:
                if (len == 0) state <= ANSWER;
                else if (!have) mem_req <= !mem_ack;
                else if (!busy && !send) begin
                    send <= 1;
                    out  <= half_b;
                    sum  <= {sum[14:0], sum[15]} + half_b;
                    half <= !half;
                    len  <= len - 1'b1;
                    if (half) begin have <= 0; at <= at + 2'd2; end
                end
            default:
                if (!busy && !send) begin
                    send <= 1;
                    out  <= n == 0 ? "K" : n == 1 ? sum[15:8] : sum[7:0];
                    n    <= n + 1'b1;
                    if (n == 2) state <= IDLE;
                end
        endcase
        if (reset) begin {state, mem_req, send, stop} <= 0; pads <= 0; end
    end
endmodule
