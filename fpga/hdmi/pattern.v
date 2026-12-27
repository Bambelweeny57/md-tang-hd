// Test picture and sound for the HDMI check.
//
// Picture: a white line around the very edge (shows overscan), a green frame
// around the Mega Drive's 320 x 224 at twice its size, colour bars, a grey
// ramp, the number of lines in the frame, and a white bar gliding across.
// Sound: a low note left, a higher one right, a third on both, then a rest;
// half a second each.
module pattern (
    input             clk,
    input       [9:0] x, y,
    input             md,              // 524 lines, else 525
    output reg  [7:0] r, g, b,
    input             tick,
    output     [15:0] left, right
);
`include "font.v"
    reg [9:0] glide = 0;
    always @(posedge clk)
        if (x == 0 && y == 481) glide <= glide >= 716 ? 10'd0 : glide + 10'd2;

    // "524 LINES", letters 4 times their size, from x = 216, y = 100
    wire [9:0] tx = x - 10'd216, ty = y - 10'd100;
    reg  [7:0] ch;
    always @* case (tx[8:5])
        0: ch = "5";
        1: ch = "2";
        2: ch = md ? "4" : "5";
        4: ch = "L";
        5: ch = "I";
        6: ch = "N";
        7: ch = "E";
        8: ch = "S";
        default: ch = " ";
    endcase
    wire [63:0] pic  = glyph(ch);
    wire        text = tx < 288 && ty < 32 && pic[{~ty[4:2], ~tx[4:2]}];

    wire edge_line = x == 0 || x == 719 || y == 0 || y == 479;
    wire in_md     = x >= 40 && x < 680 && y >= 16 && y < 464;
    wire md_edge   = in_md && (x == 40 || x == 679 || y == 16 || y == 463);
    wire [9:0] bx  = x - 10'd40;
    wire [2:0] bar = bx < 80 ? 7 : bx < 160 ? 6 : bx < 240 ? 5 : bx < 320 ? 4 :
                     bx < 400 ? 3 : bx < 480 ? 2 : bx < 560 ? 1 : 0;

    always @(posedge clk)
        if (edge_line || text)                              {r, g, b} <= 24'hFFFFFF;
        else if (md_edge)                                   {r, g, b} <= 24'h00FF00;
        else if (!in_md)                                    {r, g, b} <= 24'h000040;
        else if (y >= 180 && y < 320)                       {r, g, b} <= {{8{bar[1]}}, {8{bar[2]}}, {8{bar[0]}}};
        else if (y >= 340 && y < 390)                       {r, g, b} <= {3{bx[9:2]}};
        else if (y >= 410 && y < 440 && x >= glide && x < glide + 4) {r, g, b} <= 24'hFFFFFF;
        else                                                {r, g, b} <= 24'h101018;

    // Triangle waves, quiet: an eighth of full volume
    reg [16:0] t = 0;
    reg [15:0] pa = 0, pb = 0;
    wire [1:0] part = t < 24000 ? 0 : t < 48000 ? 1 : t < 72000 ? 2 : 3;
    always @(posedge clk) if (tick) begin
        t  <= t == 95999 ? 17'd0 : t + 1'b1;
        pa <= pa + (part == 2 ? 16'd900 : 16'd600);         // 659 : 440 Hz
        pb <= pb + (part == 2 ? 16'd900 : 16'd757);         // 659 : 554 Hz
    end
    function [15:0] tri_wave(input [15:0] p);
        tri_wave = {3'b000, p[14:2] ^ {13{p[15]}}} - 16'd4096;
    endfunction
    assign left  = part == 0 || part == 2 ? tri_wave(pa) : 16'd0;
    assign right = part == 1 || part == 2 ? tri_wave(pb) : 16'd0;
endmodule
