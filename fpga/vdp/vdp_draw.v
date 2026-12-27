// Draws one line of the Mega Drive's picture, one thing after the other: plane B,
// plane A and the window, sprites, all into one line buffer, each pixel looking
// at what is there already. At last the colours, into the buffer that is shown.
// About 2100 clocks for a full line.
//
// A word of the line buffer: 5:0 colour (palette, number), 6 it has priority,
// 7 a sprite was here, 9:8 brightness (0 shadow, 1 normal, 2 highlight).
module vdp_draw (
    input             clk,
    input             start,
    input       [8:0] line,
    input             odd,             // field, for the double resolution
    input     [191:0] regs,            // 24 registers, 0 first
    input      [21:0] vscroll,         // of whole planes, {B, A}, as the line began
    output reg        busy = 0,
    output reg        overflow = 0,    // too many sprites on the line, for a clock
    output reg        collision = 0,

    output reg [13:0] va,              // video memory: 32 bits, a clock later
    input      [31:0] vd,
    output      [5:0] vs_a,            // vertical scroll memory, at once
    input      [10:0] vs_d,
    output      [5:0] c_a,             // colours, at once
    input       [8:0] c_d,
    output reg        out_we = 0,      // the finished line: {brightness, colour}
    output reg  [8:0] out_x,
    output reg [10:0] out_d
);
    wire [7:0] r0 = regs[0*8+:8], r1 = regs[1*8+:8], r2 = regs[2*8+:8], r3 = regs[3*8+:8], r4 = regs[4*8+:8],
               r5 = regs[5*8+:8], r7 = regs[7*8+:8], r11 = regs[11*8+:8], r12 = regs[12*8+:8], r13 = regs[13*8+:8],
               r16 = regs[16*8+:8], r17 = regs[17*8+:8], r18 = regs[18*8+:8];
    wire       h40   = r12[0];
    wire       two   = r12[2:1] == 3;                       // 8 x 16 tiles, 448 lines
    wire [9:0] width = h40 ? 10'd320 : 10'd256;
    wire [9:0] y0    = two ? {line, odd} : {1'b0, line};

    localparam [4:0] IDLE = 0, HS0 = 1, HS1 = 2, PASS = 3, C0 = 4, C1 = 5, C2 = 6, C3 = 7, PIX = 8,
                     S0 = 9, S1 = 10, S2 = 11, S3 = 12, S4 = 13, T1 = 14, T2 = 15, FIN = 16, FIN2 = 17, SN = 18, WAIT = 19;
    reg [4:0] state = IDLE;
    localparam [1:0] PB = 0, PA = 1, PW = 2, PS = 3;
    reg [1:0] pass = PB;

    // ---- planes ----
    wire       is_b  = pass == PB;
    reg  [9:0] hs_a, hs_b;
    wire [9:0] hs    = is_b ? hs_b : hs_a;
    wire [9:0] sx    = -hs;
    reg        part;                                        // the first pair of cells begins left of the picture
    reg  [6:0] col;
    reg  [4:0] k;                                           // pairs of cells from the left
    reg        second;                                      // of a pair
    wire [4:0] kc = k - part;
    wire       columns = r11[2];
    assign vs_a = {kc, is_b};
    wire [10:0] scroll = columns ? (kc < 20 ? vs_d : 11'd0) : is_b ? vscroll[21:11] : vscroll[10:0];
    reg  [10:0] y;
    wire [6:0]  yt = two ? y[10:4] : {y[9:3]};
    wire [6:0]  hmask = {r16[5:4] == 3, r16[4], 5'b11111};
    wire [6:0]  wmask = {r16[1:0] == 3, r16[0], 5'b11111};
    wire [6:0]  yc = yt & hmask, xc = col & wmask;
    wire [13:0] cell_ = r16[1:0] == 3 ? {yc, xc} : r16[0] ? {1'b0, yc, xc[5:0]} : {2'b00, yc, xc[4:0]};
    wire [2:0]  base = is_b ? r4[2:0] : r2[5:3];
    wire [14:0] plane_at = {base, 12'h000} + cell_;         // in words

    // the window: from and to in pairs of cells
    wire [4:0] pairs = h40 ? 5'd20 : 5'd16;
    wire [4:0] split = r17[4:0] > pairs ? pairs : r17[4:0];
    wire       whole = r18[7] ? line[8:3] >= r18[4:0] : line[8:3] < r18[4:0];
    wire [4:0] w_from = whole ? 5'd0 : r17[7] ? split : 5'd0;
    wire [4:0] w_to   = whole || r17[7] ? pairs : split;
    wire       w_any  = w_to != w_from;
    wire [14:0] win_at = h40 ? {r3[5:2], line[7:3], k, second} : {r3[5:1], line[7:3], k[3:0], second};

    // ---- one cell of eight pixels ----
    reg signed [10:0] x;
    reg  [31:0] bits;
    reg         flip;
    reg  [2:0]  look;                                       // priority, palette
    reg  [2:0]  n;
    wire        x_in_w = x >= $signed({2'b00, w_from, 4'b0000}) && x < $signed({2'b00, w_to, 4'b0000});
    wire        x_seen = x >= 0 && x < $signed({1'b0, width});
    wire        x7_seen = x > -8 && x < $signed({1'b0, width});
    wire [15:0] name = (pass == PW ? win_at[0] : plane_at[0]) ? vd[15:0] : vd[31:16];
    wire [3:0]  row  = pass == PW ? (two ? y0[3:0] : {1'b0, line[2:0]}) : y[3:0];
    wire [3:0]  rowf = row ^ {4{name[12]}};
    wire [3:0]  value = flip ? bits[3:0] : bits[31:28];

    // ---- sprites ----
    reg  [6:0]  link, count;
    reg  [4:0]  found;
    reg  [5:0]  left;                                       // cells still to draw in this line
    reg         masks;
    reg  [31:0] s_a;                                        // Y, size, link
    reg  [15:0] s_name;
    reg  [1:0]  c_left;
    reg  [6:0]  s_cell;                                     // of the sprite's, up to 16
    wire [6:0]  max    = h40 ? 7'd80 : 7'd64;
    wire [2:0]  vsize  = s_a[9:8] + 1'b1;
    wire [9:0]  s_row  = (two ? y0 + 10'd256 : y0 + 10'd128) - (two ? s_a[25:16] : {1'b0, s_a[24:16]});
    wire        s_hit  = two ? s_row < {vsize, 4'b0000} : s_row < {vsize, 3'b000};
    wire [5:0]  s_last = two ? {vsize, 4'b0000} - 1'b1 : {vsize, 3'b000} - 1'b1;
    reg  [5:0]  s_line;                                     // in the sprite, turned over
    wire [1:0]  s_down = two ? s_line[5:4] : s_line[4:3];
    wire [13:0] s_table = {r5[6:1], r5[0] && !h40, 7'b0000000};
    wire [10:0] s_tile = s_name[10:0] + s_cell + s_down;
    wire [6:0]  next_link = s_a[6:0];
    wire        no_more = next_link == 0 || next_link >= max || count == max - 1'b1;

    always @* case (state)
        HS0:     va = {r13[5:0], 8'h00} + (r11[1:0] == 0 ? 8'd0 : r11[1:0] == 1 ? {5'd0, line[2:0]}
                                          : r11[1:0] == 2 ? {line[7:3], 3'b000} : line[7:0]);
        C1:      va = pass == PW ? win_at[14:1] : plane_at[14:1];
        C2:      va = two ? {name[9:0], rowf} : {name[10:0], rowf[2:0]};
        S0:      va = s_table + {link, 1'b0};
        S2:      va = s_table + {link, 1'b1};
        default: va = two ? {s_tile[9:0], s_line[3:0]} : {s_tile, s_line[2:0]};
    endcase

    // ---- the line buffer: read, look, write ----
    (* ram_style = "block" *) reg [9:0] lb [0:511];
    reg  [9:0] old;
    reg  [8:0] fx = 0;                                      // the last pass
    wire       fin = state == FIN;
    reg        p_v = 0;
    reg  [8:0] p_x;
    reg  [3:0] p_c;
    reg  [2:0] p_look;
    always @(posedge clk) old <= lb[fin ? fx : x[8:0]];

    wire       shade = r12[3];
    wire       solid = p_c != 0;
    wire       over  = solid && (p_look[2] || !old[6]);
    reg  [9:0] put;
    always @* begin
        put = old;
        case (pass)
            PB: put = {1'b0, p_look[2], 1'b0, solid ? {p_look, p_c} : {1'b0, r7[5:0]}};
            PA, PW: begin
                put[8] = old[8] | p_look[2];
                if (over) put[6:0] = {p_look, p_c};
            end
            default: if (solid && !old[7]) begin
                put[7] = 1;
                if (over) begin
                    if (shade && p_look[1:0] == 3 && p_c == 14)      put[9:8] = old[9:8] + 1'b1;
                    else if (shade && p_look[1:0] == 3 && p_c == 15) put[9:8] = 0;
                    else begin
                        put[6:0] = {p_look, p_c};
                        if (p_look[2] || p_c == 14) put[9:8] = 1;
                    end
                end
            end
        endcase
    end
    always @(posedge clk) if (p_v) lb[p_x] <= put;

    // ---- colours ----
    reg       f_v = 0, plain = 0;
    reg [8:0] f_x;
    wire      f_back = plain || (r0[5] && f_x < 8);
    assign c_a = f_back ? r7[5:0] : old[5:0];

    always @(posedge clk) begin
        overflow  <= 0;
        collision <= p_v && pass == PS && solid && old[7];

        p_v    <= state == PIX && x_seen && !(pass == PA && x_in_w);
        p_x    <= x[8:0];
        p_c    <= value;
        p_look <= look;

        f_v    <= fin;
        f_x    <= fx;
        out_we <= f_v;
        out_x  <= f_x;
        out_d  <= {shade && !f_back ? old[9:8] : 2'd1, c_d};

        case (state)
            IDLE: if (start) begin
                busy  <= 1;
                fx    <= 0;
                plain <= !r1[6];
                state <= r1[6] ? HS0 : FIN;
            end
            HS0: state <= HS1;
            HS1: begin
                hs_a  <= vd[25:16];
                hs_b  <= vd[9:0];
                pass  <= PB;
                state <= PASS;
            end
            PASS: begin                                     // a plane begins
                part   <= sx[3:0] != 0;
                x      <= -$signed({7'd0, sx[3:0]});
                col    <= {sx[9:4], 1'b0};
                k      <= 0;
                second <= 0;
                state  <= C0;
                if (pass == PW) begin
                    x <= {2'b00, w_from, 4'b0000};
                    k <= w_from;
                    if (!w_any) state <= SN;
                end
            end
            C0: begin
                y     <= y0 + scroll;
                state <= C1;
                // the window will be there, or it is past the end
                if (pass == PA && x_in_w && x + 7 < $signed({2'b00, w_to, 4'b0000})) begin
                    x      <= x + 8;
                    col    <= col + 1'b1;
                    second <= !second;
                    if (second) k <= k + 1'b1;
                    state  <= C0;
                end
                if (pass == PW ? k == w_to : x >= $signed({1'b0, width})) begin
                    pass  <= pass + 1'b1;
                    state <= pass == PW ? SN : PASS;
                end
            end
            C1: state <= C2;
            C2: begin
                look  <= name[15:13];
                flip  <= name[11];
                state <= C3;
            end
            C3: begin
                bits  <= vd;
                n     <= 0;
                state <= PIX;
            end
            PIX: begin
                bits <= flip ? bits >> 4 : bits << 4;
                x    <= x + 1;
                n    <= n + 1'b1;
                if (n == 7) begin
                    col    <= col + 1'b1;
                    second <= !second;
                    if (second) k <= k + 1'b1;
                    state  <= pass == PS ? T1 : C0;
                    if (pass == PS) begin
                        c_left <= c_left - 1'b1;
                        s_cell <= flip ? s_cell - vsize : s_cell + vsize;
                        if (c_left == 0 || left == 0) state <= left == 0 ? WAIT : S4;
                    end
                end
            end

            SN: begin                                       // sprites begin
                pass  <= PS;
                link  <= 0;
                count <= 0;
                found <= 0;
                masks <= 0;
                left  <= h40 ? 6'd40 : 6'd32;
                state <= S0;
            end
            S0: state <= S1;
            S1: begin
                s_a   <= vd;
                state <= S2;
            end
            S2: begin
                state <= S3;
                if (!s_hit) state <= S4;
                else if (found == (h40 ? 20 : 16)) begin
                    overflow <= 1;
                    state    <= WAIT;
                end else
                    found <= found + 1'b1;
            end
            S3: begin
                s_name <= vd[31:16];
                look   <= vd[31:29];
                flip   <= vd[27];
                s_line <= vd[28] ? s_last - s_row[5:0] : s_row[5:0];
                c_left <= s_a[11:10];
                s_cell <= vd[27] ? s_a[11:10] * vsize : 7'd0;
                x      <= $signed({2'b00, vd[8:0]}) - 11'sd128;
                if (vd[8:0] != 0) masks <= 1;
                state  <= vd[8:0] == 0 && masks ? WAIT : T1;
            end
            T1: begin                                       // a cell of a sprite
                left  <= left - 1'b1;
                state <= T2;
                if (!x7_seen) begin                         // not to be seen, but it counts
                    x      <= x + 8;
                    c_left <= c_left - 1'b1;
                    s_cell <= flip ? s_cell - vsize : s_cell + vsize;
                    state  <= left == 1 ? WAIT : c_left == 0 ? S4 : T1;
                end
            end
            T2: begin
                bits  <= vd;
                n     <= 0;
                state <= PIX;
            end
            S4: begin                                       // the next one
                link  <= next_link;
                count <= count + 1'b1;
                state <= no_more ? WAIT : S0;
            end

            WAIT: state <= p_v ? WAIT : FIN;                // the last pixel is on its way
            FIN: begin
                fx <= fx + 1'b1;
                if (fx == width - 1) state <= FIN2;
            end
            default: if (!f_v && !out_we) begin
                busy  <= 0;
                state <= IDLE;
            end
        endcase
    end
endmodule
