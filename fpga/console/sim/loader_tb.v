// The loader's commands, against a memory that answers after a while. Run by tools/test_loader.sh
`timescale 1ns/1ps
module loader_tb;
    localparam DIV = 27;
    reg clk = 0, reset = 1;
    always #5 clk = !clk;
    wire line_in, busy, line_out, got, stop, req, we;
    reg  send = 0;
    reg  [7:0] b;
    wire [7:0] r;
    wire [87:0] cart;
    wire [15:0] pads, d;
    wire [22:1] a;
    reg  [15:0] mem [0:1023], q;
    reg  ack = 0;
    wire go, go_menu, say_busy;
    reg  cart_we = 0, say = 0;
    integer goes = 0, menus = 0;
    always @(posedge clk) begin goes = goes + go; menus = menus + go_menu; end
    integer w = 0, i, bad = 0, n = 0, k;
    reg [7:0] back [0:255];
    uart_tx #(.DIV(DIV)) to (.clk(clk), .data(b), .send(send), .busy(busy), .tx(line_in));
    uart_rx #(.DIV(DIV)) from (.clk(clk), .rx(line_out), .got(got), .data(r));
    loader  #(.DIV(DIV)) dut (.clk(clk), .reset(reset), .rx(line_in), .tx(line_out), .stop(stop), .go(go), .go_menu(go_menu), .cart(cart),
        .cart_we(cart_we), .cart_d(16'hBEEF), .say(say), .say_d(8'h5A), .say_busy(say_busy), .pads(pads),
        .mem_req(req), .mem_we(we), .mem_a(a), .mem_d(d), .mem_q(q), .mem_ack(ack));
    always @(posedge clk) begin
        ack <= 0;
        if (req && !ack) begin
            w <= w + 1;
            if (w == 9) begin
                w <= 0; ack <= 1; q <= mem[a[10:1]];
                if (we) mem[a[10:1]] <= d;
            end
        end
        if (got) begin back[n] = r; n = n + 1; end
    end
    task put(input [7:0] v);
        begin
            @(posedge clk); b <= v; send <= 1;
            @(posedge clk); send <= 0;
            @(posedge clk); while (busy) @(posedge clk);
        end
    endtask
    task three(input [23:0] v); begin put(v[23:16]); put(v[15:8]); put(v[7:0]); end endtask
    task answers(input integer count);
        begin
            for (k = 0; k < 4000 * count && n < count; k = k + 1) @(posedge clk);
            repeat (400) @(posedge clk);
            if (n != count) begin bad = bad + 1; $display("WRONG: %0d bytes came, not %0d", n, count); end
            if (back[count - 3] != "K") begin bad = bad + 1; $display("WRONG: no K"); end
        end
    endtask
    task check(input ok, input [159:0] what); if (!ok) begin bad = bad + 1; $display("WRONG: %0s", what); end endtask
    reg [15:0] sum;
    initial begin
        repeat (9) @(posedge clk); reset <= 0; repeat (9) @(posedge clk);
        put("S"); answers(3); check(stop, "stop"); n = 0;
        put("F"); three(24'h000000); three(24'h000040); put(8'hA5); answers(3); n = 0;
        check(mem[0] == 16'hA5A5 && mem[31] == 16'hA5A5 && mem[32] === 16'hxxxx, "fill");
        put("W"); three(24'h000010); three(24'h000006);
        sum = 0;
        for (i = 1; i <= 6; i = i + 1) begin put(i * 37); sum = {sum[14:0], sum[15]} + (i * 37 & 255); end
        answers(3); check({back[1], back[2]} == sum, "sum of write"); n = 0;
        check(mem[7] == 16'hA5A5 && mem[8] == 16'h254A && mem[10] == 16'hB9DE && mem[11] == 16'hA5A5, "write");
        put("R"); three(24'h00000E); three(24'h00000A); answers(13);
        check(back[0] == 8'hA5 && back[2] == 8'h25 && back[7] == 8'hDE && back[8] == 8'hA5, "read"); n = 0;
        put("C"); for (i = 1; i <= 11; i = i + 1) put(i);
        answers(3); check(cart == 88'h0102030405060708090A0B, "cartridge"); n = 0;
        put("P"); put(8'h12); put(8'h34); answers(3); check(pads == 16'h1234, "pads"); n = 0;
        put("G"); answers(3); check(!stop && goes == 1 && menus == 0, "go"); n = 0;
        put("M"); answers(3); check(!stop && goes == 1 && menus == 1, "menu"); n = 0;
        @(posedge clk); cart_we <= 1; say <= 1; @(posedge clk); cart_we <= 0; say <= 0;
        @(posedge clk); #1 check(cart == 88'h030405060708090A0BBEEF && say_busy, "the menu's cartridge");
        repeat (800) @(posedge clk); check(n == 1 && back[0] == 8'h5A && !say_busy, "say");
        if (!bad) $display("loader: all good");
        $finish;
    end
endmodule
