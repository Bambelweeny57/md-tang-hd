// YM2612, our own. One calculator does the 24 operators in turn, 42 clocks each:
// 1008 clocks of 54 MHz are 144 of the 68000, one sample. The model is
// md-touch4's fm.c: the same numbers come out, but operators that are not heard
// go on running here. Not done: CSM mode, the test register, the busy flag
// (a write is over at once), the uneven steps around zero of the first DACs.
module fm (
    input             clk,
    input             reset,           // 32 clocks or more
    input             we,              // for a clock
    input       [1:0] a,
    input       [7:0] d,
    output      [7:0] status,
    output            sample,          // for a clock: new left and right from the next one on
    output reg signed [16:0] left = 0,
    output reg signed [16:0] right = 0
);
    // ---- whose turn: channel 0-2, 4-6; operator S1 S2 S3 S4; step ----
    reg  [2:0] c = 0;
    reg  [1:0] i = 0;
    reg  [5:0] t = 0;
    reg        was_reset = 0;
    wire [4:0] op = {c, i};
    wire       t_end = t == 41;
    wire       last  = c == 6 && i == 3;
    assign     sample = t_end && last;
    always @(posedge clk) begin
        t <= t_end || reset ? 6'd0 : t + 1'b1;
        if (t_end || reset) begin
            i <= i + 1'b1;
            if (i == 3) c <= c == 6 ? 3'd0 : c[1:0] == 2 ? 3'd4 : c + 1'b1;
        end
        was_reset <= reset;
        if (was_reset && !reset) {t, c, i} <= 0;            // in reset they go round to clear the memories
    end

    // ---- registers. They are zero after reset ----
    reg  [8:0] ra = 0;                                      // {part, register}
    wire       wr  = we && a[0];
    wire [7:0] r   = ra[7:0];
    wire       wok = wr && r[1:0] != 3;
    wire       wop = wok && r >= 8'h30 && r < 8'hA0;
    wire       wch = wok && r[7:4] == 4'hA;
    wire       w3  = r[3];                                  // channel 3's own numbers
    wire       g   = !ra[8];                                // the global ones are in part 0
    wire [4:0] wa  = reset ? op : {ra[8], r[1:0], r[2], r[3]};
    wire [7:0] wd  = reset ? 8'h00 : d;
    wire [3:0] wf  = reset ? op[3:0] : w3 ? {2'b10, r[1:0] == 0 ? 2'd2 : r[1:0] - 2'd1} : {1'b0, ra[8], r[1:0]};
    wire [3:0] wl  = reset ? op[3:0] : w3 ? 4'd8 : {1'b0, ra[8], r[1:0]};
    wire [2:0] wc  = reset ? c : {ra[8], r[1:0]};

    (* ram_style = "distributed" *) reg [6:0]  m_mul [0:31];
    (* ram_style = "distributed" *) reg [6:0]  m_tl  [0:31];
    (* ram_style = "distributed" *) reg [6:0]  m_ar  [0:31];
    (* ram_style = "distributed" *) reg [5:0]  m_dr  [0:31];
    (* ram_style = "distributed" *) reg [4:0]  m_sr  [0:31];
    (* ram_style = "distributed" *) reg [7:0]  m_rr  [0:31];
    (* ram_style = "distributed" *) reg [3:0]  m_ssg [0:31];
    (* ram_style = "distributed" *) reg [5:0]  m_lat [0:15];   // upper bytes wait for the lower
    (* ram_style = "distributed" *) reg [13:0] m_num [0:15];   // {block, number}
    (* ram_style = "distributed" *) reg [5:0]  m_alg [0:7];    // {feedback, algorithm}
    (* ram_style = "distributed" *) reg [6:0]  m_pan [0:7];    // {not left, not right, ams, pms}
    always @(posedge clk) begin
        if (reset || (wop && r[6:4] == 3)) m_mul[wa] <= wd[6:0];
        if (reset || (wop && r[6:4] == 4)) m_tl[wa]  <= wd[6:0];
        if (reset || (wop && r[6:4] == 5)) m_ar[wa]  <= {wd[7:6], wd[4:0]};
        if (reset || (wop && r[6:4] == 6)) m_dr[wa]  <= {wd[7], wd[4:0]};
        if (reset || (wop && r[6:4] == 7)) m_sr[wa]  <= wd[4:0];
        if (reset || (wop && r[6:4] == 0)) m_rr[wa]  <= wd;
        if (reset || (wop && r[6:4] == 1)) m_ssg[wa] <= wd[3:0];
        if (reset || (wch && r[2] && (!w3 || g)))  m_lat[wl] <= wd[5:0];
        if (reset || (wch && !r[2] && (!w3 || g))) m_num[wf] <= reset ? 14'd0 : {m_lat[wl], d};
        if (reset || (wok && r[7:2] == 6'h2C)) m_alg[wc] <= wd[5:0];
        if (reset || (wok && r[7:2] == 6'h2D)) m_pan[wc] <= reset ? 7'd0 : {~d[7:6], d[5:4], d[2:0]};
    end

    reg  [3:0] keys [0:7];
    reg        lfo_on = 0, special = 0, dac_on = 0;
    reg  [2:0] lfo_rate = 0;
    reg  [7:0] dac = 8'h80;
    reg  [6:0] lfo = 0, lfo_n = 0;
    reg  [13:0] eg_n = 0;                                   // goes on every third sample
    reg  [1:0] eg_part = 0;
    reg        eg = 0;
    reg  [6:0] lfo_top;
    integer    k;
    initial for (k = 0; k < 8; k = k + 1) keys[k] = 0;
    always @* case (lfo_rate)
        0: lfo_top = 107;  1: lfo_top = 76;  2: lfo_top = 70;  3: lfo_top = 66;
        4: lfo_top = 61;   5: lfo_top = 43;  6: lfo_top = 7;   7: lfo_top = 4;
    endcase
    always @(posedge clk) begin
        if (sample) begin
            if (lfo_on) begin
                lfo_n <= lfo_n >= lfo_top ? 7'd0 : lfo_n + 1'b1;
                if (lfo_n >= lfo_top) lfo <= lfo + 1'b1;
            end
            eg      <= eg_part == 2;
            eg_part <= eg_part == 2 ? 2'd0 : eg_part + 1'b1;
            if (eg_part == 2) eg_n <= eg_n + 1'b1;
        end
        if (we && !a[0]) ra <= {a[1], d};
        if (wr && g) case (r)
            8'h22: begin
                {lfo_on, lfo_rate} <= d[3:0];
                if (!d[3]) {lfo, lfo_n} <= 0;
            end
            8'h27: special <= d[7:6] != 0;
            8'h28: if (d[1:0] != 3) keys[d[2:0]] <= d[7:4];
            8'h2A: dac <= d;
            8'h2B: dac_on <= d[7];
            default: ;
        endcase
        if (reset) begin
            {ra, lfo_on, lfo_rate, special, dac_on, lfo, lfo_n, eg_n, eg_part, eg} <= 0;
            dac <= 8'h80;
            for (k = 0; k < 8; k = k + 1) keys[k] <= 0;
        end
    end

    // ---- timers: A counts samples, B every 16th ----
    reg  [9:0] ta = 0, na = 0;
    reg  [7:0] tb = 0;
    reg  [11:0] nb = 0;
    reg  [3:0] tc = 0;                                      // B's flag, A's flag, run B, run A
    reg  [1:0] flags = 0;
    assign status = {6'd0, flags};
    always @(posedge clk) begin
        if (sample) begin
            na <= na + 1'b1;
            nb <= nb + 1'b1;
            if (&na) begin
                na <= ta;
                if (tc[0] && tc[2]) flags[0] <= 1;
            end
            if (&nb) begin
                nb <= {tb, 4'd0};
                if (tc[1] && tc[3]) flags[1] <= 1;
            end
        end
        if (wr && g) case (r)
            8'h24: ta[9:2] <= d;
            8'h25: ta[1:0] <= d[1:0];
            8'h26: tb <= d;
            8'h27: begin
                tc <= d[3:0];
                if (d[0] && !tc[0]) na <= ta;
                if (d[1] && !tc[1]) nb <= {tb, 4'd0};
                if (d[4]) flags[0] <= 0;
                if (d[5]) flags[1] <= 0;
            end
            default: ;
        endcase
        if (reset) {ta, tb, tc, flags} <= 0;
    end

    // ---- this operator's registers ----
    wire [2:0] dt;
    wire [3:0] mul, ssg, sl, rr;
    wire [1:0] ks, ams;
    wire [4:0] ar, dr, sr;
    wire       am_on, no_l, no_r;
    wire [2:0] pms, fb, alg;
    wire [6:0] tl = m_tl[op];
    assign {dt, mul}   = m_mul[op];
    assign {ks, ar}    = m_ar[op];
    assign {am_on, dr} = m_dr[op];
    assign sr          = m_sr[op];
    assign {sl, rr}    = m_rr[op];
    assign ssg         = m_ssg[op];
    assign {fb, alg}   = m_alg[c];
    assign {no_l, no_r, ams, pms} = m_pan[c];
    wire [13:0] num = m_num[special && c == 2 && i != 3 ? {2'b10, i} : {1'b0, c}];
    wire [2:0]  block = num[13:11];
    wire [10:0] fnum  = num[10:0];
    wire [4:0]  kc = {block, fnum[10], fnum[10] ? |fnum[9:7] : &fnum[9:7]};

    // ---- tables ----
    reg  [11:0] rom [0:1023];
    initial $readmemh("fm_rom.hex", rom);
    reg  [9:0]  rom_a, wi;
    reg  [11:0] rom_q;
    reg  [12:0] l;                                          // the wave as a logarithm
    wire [2:0]  q = lfo[4:2] ^ {3{lfo[5]}};
    always @* begin
        if (t == 0)       rom_a = {4'b1010, pms, q};
        else if (t < 14)  rom_a = {3'b100, dt[1:0], kc};
        else if (t < 17)  rom_a = {2'b00, wi[7:0] ^ {8{wi[8]}}};
        else              rom_a = {2'b01, l[7:0]};
    end
    always @(posedge clk) rom_q <= rom[rom_a];

    // ---- its running state ----
    localparam [1:0] ATTACK = 0, DECAY = 1, SUSTAIN = 2, RELEASE = 3;
    (* ram_style = "distributed" *) reg [33:0] state [0:31];
    reg  [19:0] phase;
    reg  [9:0]  att;
    reg  [1:0]  st;
    reg         key, inv, started;
    always @(posedge clk)
        if (reset || t == 34) state[op] <= reset ? {20'd0, 10'h3ff, RELEASE, 2'b00} : {phase, att, st, key, inv};

    // ---- the envelope's rate and step ----
    reg  [4:0]  r5;
    wire [1:0]  rs = t < 6 ? ATTACK : st;
    always @* case (rs)
        ATTACK:  r5 = ar;
        DECAY:   r5 = dr;
        SUSTAIN: r5 = sr;
        RELEASE: r5 = {rr, 1'b1};
    endcase
    wire [4:0]  extra = kc >> (2'd3 - ks);
    wire [6:0]  rate_n = {1'b0, r5, 1'b0} + extra;
    reg  [5:0]  rate;
    wire        quick = rate >= 62;
    wire [3:0]  sh = 4'd11 - rate[5:2];                     // below 48
    wire [10:0] below = ~(11'h7ff << sh);
    reg  [2:0]  at;
    reg         on_time, go;                                // go: it moves, by 2 ** by
    reg  [1:0]  by;
    reg  [7:0]  slow, fast;
    always @* begin
        case (rate[1:0])
            0: begin slow = 8'haa; fast = 8'h00; end
            1: begin slow = 8'hba; fast = 8'h88; end
            2: begin slow = 8'hee; fast = 8'haa; end
            3: begin slow = 8'hfe; fast = 8'hee; end
        endcase
        if (rate < 4) slow = 8'haa;
    end
    wire [9:0]  sus = sl == 15 ? 10'h3e0 : {1'b0, sl, 5'd0};
    wire signed [10:0] down = $signed({1'b1, ~att}) >>> (3'd4 - by);
    wire [10:0] up   = ssg[3] ? 11'd4 << by : 11'd1 << by;
    wire [11:0] att_n = {2'b00, att} + (st == ATTACK ? {down[10], down} : {1'b0, up});

    // ---- modulation: the sum of two earlier outputs, shifted ----
    reg  signed [13:0] s1, s2, s3;
    (* ram_style = "distributed" *) reg [27:0] back [0:7];
    wire [27:0] bk = back[c];
    reg  signed [13:0] mx, my;
    always @* begin
        mx = 0; my = 0;
        case (i)
            0: if (fb != 0) begin mx = bk[13:0]; my = bk[27:14]; end
            1: if (alg != 1 && alg != 2 && alg != 7) mx = s1;
            2: case (alg)
                0, 2: mx = s2;
                1:    begin mx = s2; my = s1; end
                5:    mx = s1;
                default: ;
            endcase
            3: case (alg)
                0, 1, 4: mx = s3;
                2:       begin mx = s3; my = s1; end
                3:       begin mx = s3; my = s2; end
                5:       mx = s1;
                default: ;
            endcase
        endcase
    end
    reg  signed [14:0] mod;
    reg  [3:0]  mod_n;

    // ---- the frequency ----
    reg  [15:0] vib;
    reg  [18:0] fs;
    reg  [2:0]  fs_n;
    reg  [16:0] fd;
    reg  [20:0] fm_;
    wire [11:0] fn2 = lfo[6] ? {fnum, 1'b0} - {4'd0, vib[15:8]} : {fnum, 1'b0} + {4'd0, vib[15:8]};

    // ---- loudness, and the wave ----
    wire [6:0]  trem  = {lfo[6] ? lfo[5:0] : ~lfo[5:0], 1'b0};
    wire [6:0]  trem_s = !lfo_on || !am_on || ams == 0 ? 7'd0 : ams == 1 ? trem >> 3 : ams == 2 ? trem >> 1 : trem;
    reg  [11:0] loud;
    wire [9:0]  loud_c = loud[11:10] != 0 ? 10'h3ff : loud[9:0];
    reg  signed [13:0] w;
    reg  [4:0]  w_n;
    reg  signed [10:0] acc;                                 // the channel, without the 5 bits its DAC has not
    wire        heard = alg == 7 || i == 3 || (alg >= 5 && i != 0) || (alg == 4 && i == 1);
    wire        is_dac = dac_on && c == 6;
    wire signed [16:0] ch_v = is_dac ? {{3{!dac[7]}}, !dac[7], dac[6:0], 6'd0}
                            : {acc[10] != acc[9] || acc[9] != acc[8] ? {{4{acc[10]}}, {8{!acc[10]}}} : {{3{acc[10]}}, acc[8:0]}, 5'd0};
    reg  signed [16:0] sum_l, sum_r;

    always @(posedge clk) begin
        // envelope
        rate <= r5 == 0 ? 6'd0 : rate_n[6] ? 6'd63 : rate_n[5:0];
        case (t)
            0: {phase, att, st, key, inv} <= state[op];
            1: begin                                        // key on, key off
                started <= 0;
                key     <= keys[c][i];
                if (keys[c][i] && !key) begin
                    phase   <= 0;
                    inv     <= ssg[3] && ssg[2];
                    st      <= ATTACK;
                    started <= 1;
                end
                if (!keys[c][i] && key) begin
                    if (st != RELEASE && ssg[3] && inv) att <= 10'h200 - att;
                    inv <= 0;
                    st  <= RELEASE;
                end
            end
            2: if (started && quick) att <= 0;
            3: if (!ssg[3]) inv <= 0;                       // SSG-EG: half way down it starts again, turns or stays
               else if (att[9]) begin
                    if (ssg[0]) begin
                        inv <= ssg[2] ^ ssg[1];
                        if (st != ATTACK) att <= ssg[2] ^ ssg[1] ? 10'h200 : 10'h3ff;
                    end else begin
                        if (ssg[1]) inv <= !inv; else phase <= 0;
                        if (st == DECAY || st == SUSTAIN) begin
                            st <= ATTACK;
                            if (quick) att <= 0;
                        end
                    end
                    if (st == RELEASE) att <= 10'h3ff;
               end
            4: if (eg && st == ATTACK && att == 0) st <= DECAY;
            5: if (eg && st == DECAY && att >= sus) st <= SUSTAIN;
            7: begin
                at      <= rate >= 48 ? eg_n[2:0] : eg_n >> sh;
                on_time <= (eg_n[10:0] & below) == 0;
            end
            8: begin
                go <= eg && rate >= 2 && (rate >= 48 || (on_time && slow[at]));
                by <= rate < 48 ? 2'd0 : rate >= 60 ? 2'd3 : rate[3:2] + fast[at];
            end
            9: if (go && !(st == ATTACK ? quick : ssg[3] && att[9])) att <= st != ATTACK && att_n[11:10] != 0 ? 10'h3ff : att_n[9:0];
            default: ;
        endcase
        case (t)
            10: loud <= inv ? {2'b00, 10'h200 - att} : {2'b00, att};
            11: loud <= loud + {tl, 3'd0};
            12: loud <= loud + trem_s;
            default: ;
        endcase
        // frequency
        if (t == 1) vib <= fnum * rom_q[4:0];
        if (t == 2) begin fs <= fn2; fs_n <= block; end
        else if (fs_n != 0) begin fs <= fs << 1; fs_n <= fs_n - 1'b1; end
        if (t == 11) fd  <= dt[2] ? fs[18:2] - rom_q[4:0] : fs[18:2] + rom_q[4:0];
        if (t == 12) fm_ <= fd * mul;
        if (t == 13) phase <= phase + (mul == 0 ? {4'd0, fd[16:1]} : fm_[19:0]);
        // modulation
        if (t == 0) begin
            mod   <= mx + my;
            mod_n <= i == 0 ? 4'd10 - fb : 4'd1;
        end else if (mod_n != 0) begin
            mod   <= mod >>> 1;
            mod_n <= mod_n - 1'b1;
        end
        // wave
        if (t == 14) wi <= phase[19:10] + mod[9:0];
        if (t == 16) l  <= rom_q + {loud_c, 2'b00};
        if (t == 18) begin
            w   <= l[12:8] >= 13 ? 14'd0 : {1'b0, rom_q[10:0], 2'b00};
            w_n <= l[12:8] >= 13 ? 5'd0 : l[12:8];
        end else if (w_n != 0) begin
            w   <= w >> 1;
            w_n <= w_n - 1'b1;
        end
        if (t == 32 && wi[9]) w <= -w;
        if (t == 33) begin
            case (i)
                0: s1 <= w;
                1: s2 <= w;
                2: s3 <= w;
                default: ;
            endcase
            acc <= (i == 0 ? 11'sd0 : acc) + (heard ? {{2{w[13]}}, w[13:5]} : 11'sd0);
        end
        if (t == 35 && i == 3) begin
            sum_l <= (c == 0 ? 17'sd0 : sum_l) + (no_l ? 17'sd0 : ch_v);
            sum_r <= (c == 0 ? 17'sd0 : sum_r) + (no_r ? 17'sd0 : ch_v);
        end
        if (sample) begin left <= sum_l; right <= sum_r; end
        if (reset) {left, right} <= 0;
    end
    always @(posedge clk) if (reset || (t == 33 && i == 0)) back[c] <= reset ? 28'd0 : {bk[13:0], w};
endmodule
