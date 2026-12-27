// The 68000 on its own on the board, at 54 MHz and the console's speed (a
// seventh of that). It runs program.hex from block RAM: twice a second an
// interrupt wakes it from STOP, and it calculates and prints over USB serial
//   68000: 1356 1B5E 028C nnnn
// = 1+..+99, 1234 x 5678 / 1000 and what is left, the number of interrupts.
module top (
    input        clk,              // 27 MHz crystal
    output [5:0] led,              // active low: halted (as), then the count
    output       uart_tx
);
    wire c, lock;
    rPLL #(.FCLKIN("27"), .DEVICE("GW2AR-18C"), .IDIV_SEL(0), .FBDIV_SEL(1), .ODIV_SEL(16)) pll (
        .CLKIN(clk), .CLKOUT(c), .LOCK(lock), .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(), .RESET(1'b0), .RESET_P(1'b0),
        .CLKFB(1'b0), .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0), .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0));

    reg [7:0] rcnt = 0;
    wire      reset = !rcnt[7];
    always @(posedge c or negedge lock) if (!lock) rcnt <= 0; else if (reset) rcnt <= rcnt + 1'b1;

    reg [2:0] div = 0;
    wire ce = div == 6;
    always @(posedge c) div <= ce ? 3'd0 : div + 1'b1;

    wire [23:1] addr;
    wire        as, we, uds, lds, iack;
    wire [15:0] dout;
    reg  [15:0] ram [0:1023];
    initial $readmemh("program.hex", ram);
    reg  [15:0] q;
    wire io = addr[15:13] == 7;
    always @(posedge c) begin
        if (as && we && !io && uds && lds) ram[addr[10:1]] <= dout;    // words are enough here
        q <= ram[addr[10:1]];
    end

    wire busy;
    reg  send = 0, as_d = 0;
    reg  [7:0] ch;
    always @(posedge c) begin
        as_d <= as;
        send <= as && !as_d && we && io;
        if (as && !as_d) ch <= dout[15:8];
    end
    uart_tx #(.DIV(469)) uart (.clk(c), .data(ch), .send(send), .busy(busy), .tx(uart_tx));

    reg [24:0] t = 0;
    reg        due = 0;
    reg [4:0]  n = 0;
    always @(posedge c) begin
        t <= t == 26999999 ? 25'd0 : t + 1'b1;
        if (t == 0) due <= 1;
        else if (iack) begin due <= 0; n <= n + 1'b1; end
    end
    assign led = ~{as, n};

    m68k cpu (.clk(c), .reset(reset), .ce(ce), .addr(addr), .as(as), .we(we), .uds(uds), .lds(lds), .d_out(dout),
              .d_in(io ? {7'b0, busy, 8'b0} : q), .ack(1'b1), .ipl({due, due, 1'b0}), .iack(iack), .rst_out());
endmodule
