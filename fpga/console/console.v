// The console: the machine, the menu with the SD card, and the loader for games from the PC, with
// one port to the memory. All but the clocks, the SDRAM and HDMI, so that it can be simulated.
module console #(
    parameter LINE = 3440
) (
    input         clk,                 // 54 MHz
    input         reset,
    input         to_menu,             // the button, or the switch: high when pressed
    // the connectors, low when pressed: {C or START, B or A, right, left, down, up}; pad_th is what they choose with
    input   [5:0] pin1, pin2,
    output  [1:0] pad_th,
    // memory, as machine.v has it
    output        mem_req, mem_we,
    output [22:1] mem_a,
    output [15:0] mem_d,
    output  [1:0] mem_be,
    input  [15:0] mem_q,
    input         mem_ack,
    input         rx,
    output        tx,
    output        sd_clk, sd_cs, sd_mosi,
    input         sd_miso,
    // picture and sound
    output        line_1, h40, v30,
    input         px_clk,
    input   [9:0] px_a,
    output [10:0] px_q,
    output            o_we,
    output     [19:0] o_px,
    output      [8:0] o_line,
    output               sample,
    output signed [15:0] left, right,
    output reg    menu = 1
);
    wire        stop, l_req, l_we, l_ack, l_go, l_menu, b_req, b_ack, cart_we, start, tx_send;
    wire [22:1] l_a, b_a, m_a;
    wire [15:0] l_d, b_d, m_d, pads, x_d, x_q;
    wire  [7:0] tx_d;
    wire        m_req, m_we, x_go, x_we, x_regs, tx_busy;
    wire  [1:0] m_be;
    wire [12:1] x_a;
    wire [87:0] cart;                                       // {pal, abroad, big, sram, sram_first, ee, 2 spare, sram_from, sram_to, ee_wires}

    loader pc (.clk(clk), .reset(reset), .rx(rx), .tx(tx), .stop(stop), .go(l_go), .go_menu(l_menu), .cart(cart), .cart_we(cart_we), .cart_d(x_d),
               .say(tx_send), .say_d(tx_d), .say_busy(tx_busy), .pads(pads), .mem_req(l_req), .mem_we(l_we), .mem_a(l_a), .mem_d(l_d),
               .mem_q(mem_q), .mem_ack(l_ack));

    // ---- a new start. The FM wants a while in reset ----
    reg  [7:0] off = 0;
    reg  [1:0] key = 0;
    reg [17:0] held = 0;                                    // 5 ms: a loose wire is not a press
    wire       pressed = &held;
    always @(posedge clk) begin
        key  <= {key[0], to_menu};
        held <= !key[1] ? 18'd0 : held + !pressed;
        if (off[7] == 0) off <= off + 1'b1;
        if (l_go || start) begin menu <= 0; off <= 0; end
        if (l_menu || pressed) begin menu <= 1; off <= 0; end
        if (stop) off <= 0;
        if (reset) begin menu <= 1; off <= 0; end
    end
    wire rst = !off[7];

    // ---- memory: the loader's while the machine stands still. Blocks from the card go in between ----
    reg  own_b = 0;
    wire a_req = stop ? l_req : m_req;
    always @(posedge clk) own_b <= !reset && (own_b ? !mem_ack : b_req && !b_ack && !a_req);
    assign mem_req = own_b || a_req;
    assign mem_we  = own_b || (stop ? l_we : m_we);
    assign mem_a   = own_b ? b_a : stop ? l_a : m_a;
    assign mem_d   = own_b ? b_d : stop ? l_d : m_d;
    assign mem_be  = own_b || stop ? 2'b11 : m_be;
    assign b_ack   = own_b && mem_ack;
    assign l_ack   = !own_b && stop && mem_ack;

    boot card (.clk(clk), .reset(rst), .go(x_go), .we(x_we), .regs(x_regs), .a(x_a), .d(x_d), .q(x_q), .cart_we(cart_we), .start(start),
               .tx_send(tx_send), .tx_d(tx_d), .tx_busy(tx_busy), .mem_req(b_req), .mem_a(b_a), .mem_d(b_d), .mem_ack(b_ack),
               .sd_clk(sd_clk), .sd_cs(sd_cs), .sd_mosi(sd_mosi), .sd_miso(sd_miso));

    // ---- pads: what is plugged in, and the PC's, which are only there once a button of theirs was used ----
    function [6:0] pad(input [7:0] p, input there, input th, input [5:0] pin);
        pad = {th, pin & (!there ? 6'h3f : th ? ~p[5:0] : {~p[7:6], 2'b00, ~p[1:0]})};      // with three buttons
    endfunction
    wire [1:0] th;
    reg  [1:0] there = 0;
    reg  [5:0] p1 = 6'h3f, p1_in = 6'h3f, p2 = 6'h3f, p2_in = 6'h3f;
    assign     pad_th = th;
    always @(posedge clk) begin
        {p1, p1_in} <= {p1_in, pin1};
        {p2, p2_in} <= {p2_in, pin2};
        there <= reset ? 2'b00 : there | {|pads[7:0], |pads[15:8]};
    end
    machine #(.LINE(LINE)) md (.clk(clk), .reset(rst), .menu(menu), .pal(cart[87] && !menu), .abroad(cart[86]), .big(cart[85] && !menu),
                .sram(cart[84] && !menu), .sram_first(cart[83]), .ee(cart[82] && !menu), .sram_from(cart[79:57]), .sram_to(cart[55:33]), .ee_wires(cart[31:0]),
                .x_go(x_go), .x_we(x_we), .x_regs(x_regs), .x_a(x_a), .x_d(x_d), .x_q(x_q),
                .mem_req(m_req), .mem_we(m_we), .mem_a(m_a), .mem_d(m_d), .mem_be(m_be), .mem_q(mem_q), .mem_ack(!own_b && !stop && mem_ack),
                .pad1(pad(pads[15:8], there[0], th[0], p1)), .pad2(pad(pads[7:0], there[1], th[1], p2)), .pad_th(th),
                .line_1(line_1), .h40(h40), .v30(v30), .px_clk(px_clk), .px_a(px_a), .px_q(px_q), .o_we(o_we), .o_px(o_px), .o_line(o_line),
                .sample(sample), .left(left), .right(right));
endmodule
