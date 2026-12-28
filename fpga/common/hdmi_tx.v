// HDMI sender: 720 x 480 progressive with 48 kHz stereo sound, 27 MHz pixels.
// Makes the timing, and the three channels' 10 bit symbols; hdmi_phy.v sends them.
//
// h_total and v_total are taken over at the end of a frame: 858 x 525 is the
// standard's 59.94 Hz, 860 x 524 is the Mega Drive's 59.92 Hz.
//
// x and y count the pixels; r, g, b are wanted one clock later. audio_l and
// audio_r are taken when audio_tick is high.
//
// Every line carries one data island in its horizontal blanking, two packets:
//   x 720 control, 726 preamble, 734 guard, 736 packet A, 768 packet B, 800 guard
// Packet A holds the sound samples since the last line (0 to 2). Packet B is the
// clock regeneration packet once a millisecond, else on two lines of each frame
// an infoframe (picture, sound), else empty.
module hdmi_tx (
    input             clk,
    input       [9:0] h_total,
    input       [9:0] v_total,
    input             sync,            // a change: now it should be at x = 0, y = sync_y (or tie it to 0)
    input       [9:0] sync_y,
    input       [6:0] vic,             // 2 = standard 480p 4:3, 0 = none
    output reg  [9:0] x = 0,
    output reg  [9:0] y = 0,
    input       [7:0] r, g, b,
    output reg        audio_tick = 0,
    input      [15:0] audio_l, audio_r,
    output reg  [9:0] sym0, sym1, sym2 // blue, green, red
);
    // ---- timing ----
    reg [9:0] ht = 860, vt = 524;
    reg [2:0] sync_d = 0;
    wire x_end = x == ht - 1;
    wire y_end = y == vt - 1;
    always @(posedge clk) begin
        x <= x_end ? 10'd0 : x + 1'b1;
        if (x_end) y <= y_end ? 10'd0 : y + 1'b1;
        if (x_end && y_end) begin
            ht <= h_total;
            vt <= v_total;
        end
        // Only if it is out by more than the uncertainty between the two clocks
        sync_d <= {sync_d[1:0], sync};
        if (sync_d[2] != sync_d[1] && !(y == sync_y && x < 8)) begin
            x <= 4;
            y <= sync_y;
        end
    end

    // ---- sound: 27 MHz x 2 / 1125 = 48 kHz exactly ----
    reg [10:0] acc = 0;
    always @(posedge clk) begin
        audio_tick <= acc >= 1123;
        acc        <= acc >= 1123 ? acc - 11'd1123 : acc + 11'd2;
    end

    reg [31:0] smp0, smp1;             // samples waiting, {right, left}
    reg [1:0]  waiting = 0;
    reg [7:0]  frame = 0;              // place of smp0 in the block of 192
    reg [5:0]  acr_cnt = 0;
    reg        acr_due = 0;
    wire [7:0] frame1  = frame == 191 ? 8'd0 : frame + 1'b1;

    wire load_a = x == 735;
    wire load_b = x == 767;

    always @(posedge clk) begin
        if (load_a) begin
            waiting <= audio_tick;
            if (waiting == 1) frame <= frame1;
            if (waiting == 2) frame <= frame1 == 191 ? 8'd0 : frame1 + 1'b1;
        end else if (audio_tick)
            waiting <= waiting + 1'b1;
        if (audio_tick) begin
            if (load_a || waiting == 0) smp0 <= {audio_r, audio_l};
            else                        smp1 <= {audio_r, audio_l};
            acr_cnt <= acr_cnt == 47 ? 6'd0 : acr_cnt + 1'b1;
        end
        // 128 x 48000 / 6144 = every 48 samples
        if (audio_tick && acr_cnt == 47) acr_due <= 1;
        else if (load_b)                 acr_due <= 0;
    end

    // Channel status, one bit per frame: consumer, PCM, copying allowed,
    // channel number (bits 20-23), 48 kHz (bit 25), 16 bits (bit 33)
    function status(input [7:0] n, input right);
        status = n == 2 || n == 25 || n == 33 || (n == 20 && !right) || (n == 21 && right);
    endfunction
    // One sample of each side as 56 bits: 24 + 24 + parity, status, user, valid
    function [55:0] sample(input [31:0] s, input [7:0] n);
        reg cl, cr;
        begin
            cl = status(n, 1'b0);
            cr = status(n, 1'b1);
            sample = {^s[31:16] ^ cr, cr, 2'b00, ^s[15:0] ^ cl, cl, 2'b00,
                      s[31:16], 8'h00, s[15:0], 8'h00};
        end
    endfunction

    // ---- packets, sent bit 0 first, each part followed by its 8 check bits ----
    localparam [19:0] N = 6144, CTS = 27000;
    reg [23:0] hd;                     // header: 1 bit a clock
    reg [55:0] s0, s1;                 // subpackets 0 and 1: 2 bits a clock
    reg        dup = 0;                // 2 and 3 (and 1) repeat 0, else are empty
    reg [7:0]  eh = 0, e0 = 0, e1 = 0;

    function [7:0] ecc(input [7:0] e, input d);
        ecc = {1'b0, e[7:1]} ^ (e[0] ^ d ? 8'h83 : 8'h00);
    endfunction
    function [7:0] ecc2(input [7:0] e, input [1:0] d);
        ecc2 = ecc(ecc(e, d[0]), d[1]);
    endfunction

    wire [4:0] i      = x[4:0];
    wire       hd_bit = i < 24 ? hd[0]   : eh[0];
    wire [1:0] s0_bit = i < 28 ? s0[1:0] : e0[1:0];
    wire [1:0] s1_bit = i < 28 ? s1[1:0] : e1[1:0];
    wire [1:0] s2_bit = dup ? s0_bit : 2'b00;
    wire [1:0] s1_out = dup ? s0_bit : s1_bit;

    wire [7:0] avi_sum = 8'h95 - vic;   // all of it is to be seen (no overscan), and it is a game

    always @(posedge clk) begin
        hd <= hd >> 1;
        s0 <= s0 >> 2;
        s1 <= s1 >> 2;
        eh <= i < 24 ? ecc(eh, hd[0])     : eh >> 1;
        e0 <= i < 28 ? ecc2(e0, s0[1:0])  : e0 >> 2;
        e1 <= i < 28 ? ecc2(e1, s1[1:0])  : e1 >> 2;
        if (load_a || load_b) begin
            {eh, e0, e1} <= 0;
            {hd, s0, s1} <= 0;
            dup <= 0;
        end
        if (load_a && waiting != 0) begin
            // which samples are there, and which of them start a block
            hd <= {2'b00, waiting == 2 && frame1 == 0, frame == 0, 4'b0000,
                   6'b000000, waiting == 2, 1'b1, 8'h02};
            s0 <= sample(smp0, frame);
            if (waiting == 2) s1 <= sample(smp1, frame1);
        end
        if (load_b) begin
            if (acr_due) begin
                hd  <= 24'h000001;
                s0  <= {N[7:0], N[15:8], 4'h0, N[19:16],
                        CTS[7:0], CTS[15:8], 4'h0, CTS[19:16], 8'h00};
                dup <= 1;
            end else if (y == 500 || y == 502) begin
                hd <= 24'h0D0282;      // picture: RGB, 4:3
                s0 <= {16'h0030, 1'b0, vic, 8'h80, 8'h18, 8'h12, avi_sum};
            end else if (y == 504 || y == 506) begin
                hd <= 24'h0A0184;      // sound: 2 channels, the rest as in the stream
                s0 <= {40'h0, 8'h01, 8'h70};
            end
        end
    end

    // ---- what is on the wire at this x, a clock later together with r, g, b ----
    localparam [2:0] CONTROL = 0, V_PRE = 1, V_GUARD = 2, D_PRE = 3, D_GUARD = 4, DATA = 5;
    reg [2:0] period = CONTROL;
    reg       de = 0, hs = 1, vs = 1;
    reg [3:0] t0, t1, t2;
    wire      before_video = y_end || y < 479;

    always @(posedge clk) begin
        de <= x < 720 && y < 480;
        hs <= !(x >= 736 && x < 798);
        if (x == 736) vs <= !(y >= 488 && y < 494);

        if (x >= 726 && x < 734)                                       period <= D_PRE;
        else if (x == 734 || x == 735 || x == 800 || x == 801)         period <= D_GUARD;
        else if (x >= 736 && x < 800)                                  period <= DATA;
        else if (before_video && x >= ht - 2)                          period <= V_GUARD;
        else if (before_video && x >= ht - 10)                         period <= V_PRE;
        else                                                           period <= CONTROL;

        t0 <= {x != 736, hd_bit, 2'b00};
        t1 <= {s2_bit[0], s2_bit[0], s1_out[0], s0_bit[0]};
        t2 <= {s2_bit[1], s2_bit[1], s1_out[1], s0_bit[1]};
    end

    // ---- symbols ----
    function [9:0] terc4(input [3:0] d);
        case (d)
            4'h0: terc4 = 10'b1010011100;
            4'h1: terc4 = 10'b1001100011;
            4'h2: terc4 = 10'b1011100100;
            4'h3: terc4 = 10'b1011100010;
            4'h4: terc4 = 10'b0101110001;
            4'h5: terc4 = 10'b0100011110;
            4'h6: terc4 = 10'b0110001110;
            4'h7: terc4 = 10'b0100111100;
            4'h8: terc4 = 10'b1011001100;
            4'h9: terc4 = 10'b0100111001;
            4'hA: terc4 = 10'b0110011100;
            4'hB: terc4 = 10'b1011000110;
            4'hC: terc4 = 10'b1010001110;
            4'hD: terc4 = 10'b1001110001;
            4'hE: terc4 = 10'b0101100011;
            4'hF: terc4 = 10'b1011000011;
        endcase
    endfunction

    // The encoders take a clock, so the islands do too
    wire [9:0] enc0, enc1, enc2;
    wire [1:0] c1 = {1'b0, period == V_PRE || period == D_PRE};
    wire [1:0] c2 = {1'b0, period == D_PRE};
    tmds_encoder enc_b (.clk(clk), .d(b), .c({vs, hs}), .de(de), .q(enc0));
    tmds_encoder enc_g (.clk(clk), .d(g), .c(c1),       .de(de), .q(enc1));
    tmds_encoder enc_r (.clk(clk), .d(r), .c(c2),       .de(de), .q(enc2));

    reg [2:0] period_d = CONTROL;
    reg [9:0] isl0, isl1, isl2;
    always @(posedge clk) begin
        period_d <= period;
        isl0 <= period == V_GUARD ? 10'b1011001100
              : terc4(period == D_GUARD ? {2'b11, vs, hs} : {t0[3:2], vs, hs});
        isl1 <= period == DATA ? terc4(t1) : 10'b0100110011;
        isl2 <= period == DATA ? terc4(t2)
              : period == V_GUARD ? 10'b1011001100 : 10'b0100110011;
        if (period_d == V_GUARD || period_d == D_GUARD || period_d == DATA)
            {sym0, sym1, sym2} <= {isl0, isl1, isl2};
        else
            {sym0, sym1, sym2} <= {enc0, enc1, enc2};
    end
endmodule
