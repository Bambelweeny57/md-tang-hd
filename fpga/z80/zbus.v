// The sound side: the Z80 with its 8 KB, and what both CPUs reach there.
//   Z80:   0000 RAM (twice), 4000 YM2612, 6000 bank register, 7F11 PSG, 8000 a window of 32 KB on the 68000's bus
//   68000: A00000 the same, while it has the bus; A11100 asks for the bus, A11200 is the reset
module zbus (
    input             clk,
    input             reset,
    input             rst,             // the 68000's RESET instruction
    // the 68000's bus cycle. sel: A00000-A0FFFF, ctl: A11100-A112FF
    input             sel, ctl, we, uds, lds,
    input      [15:1] a,
    input      [15:0] d,
    output     [15:0] q,
    output            ack,
    input             int_,
    output            chip_reset,      // the Z80's reset is the YM2612's too
    output reg        fm_we = 0,
    output reg  [1:0] fm_a = 0,
    output reg  [7:0] fm_d = 0,
    input       [7:0] fm_q,
    output reg        psg_we = 0,
    // the window: w_req until w_ack
    output            w_req, w_we,
    output     [23:0] w_a,
    output      [7:0] w_d,
    input       [7:0] w_q,
    input             w_ack
);
    reg        want = 0, run = 0;                           // the 68000 wants the bus; reset is off
    assign     chip_reset = reset || rst || !run;
    wire [15:0] za;
    wire [7:0] zd;
    wire       zrd, zwr, zio, busy = zrd || zwr;
    reg        mine = 0;                                    // the 68000 has the bus
    reg  [3:0] div = 0;
    reg        zack = 0, zage = 0;
    reg  [7:0] zq;
    reg  [8:0] bank = 0;
    z80 cpu (.clk(clk), .reset(chip_reset), .ce(div == 0 && !want && !mine), .addr(za), .dout(zd), .din(zq), .rd(zrd), .wr(zwr),
             .io(zio), .m1(), .ack(zack), .int_(int_), .inta());

    // one address for both
    wire [15:0] at  = mine ? {1'b0, a[14:1], !uds} : za;
    wire [7:0]  wd  = mine ? (uds ? d[15:8] : d[7:0]) : zd;
    reg  [1:0]  age = 0;                                    // clocks of the 68000's cycle
    wire        go  = mine ? sel && age == 0 : busy && !zage && !zio;      // the first clock
    wire        w   = mine ? we : zwr;
    wire        is_ram = at[15:14] == 0, is_fm = at[15:13] == 3'b010, is_bank = at[15:8] == 8'h60, is_psg = at[15:5] == 11'b0111_1111_000;
    reg  [7:0]  ram [0:8191];
    reg  [7:0]  ram_q;
    always @(posedge clk) begin
        ram_q <= ram[at[12:0]];
        if (go && w && is_ram) ram[at[12:0]] <= wd;
    end
    reg         from_ram = 0;
    wire [7:0]  got = from_ram ? ram_q : is_fm ? fm_q : 8'hff;

    wire        window = za[15] && !zio;
    assign      w_req = busy && window && !zack;
    assign      w_we  = zwr;
    assign      w_a   = {bank, za[14:0]};
    assign      w_d   = zd;

    wire [7:0]  ctl_q = {7'd0, !mine};
    assign      q   = ctl ? {ctl_q, ctl_q} : mine ? {got, got} : 16'hffff;
    assign      ack = age == 3;
    always @(posedge clk) begin
        div  <= div == 14 ? 4'd0 : div + 1'b1;
        mine <= want && (mine || !busy);
        age  <= !(sel || ctl) ? 2'd0 : age == 3 ? 2'd3 : age + 1'b1;
        from_ram <= is_ram;
        // the Z80's cycle: the memory's answer is there a clock later
        zage <= busy && !zack;
        zack <= busy && !zack && (window ? w_ack : zage);
        zq   <= zio ? 8'hff : window ? w_q : got;

        fm_we  <= go && w && is_fm;
        fm_a   <= at[1:0];
        fm_d   <= wd;
        psg_we <= go && w && is_psg && at[4:3] == 2;
        if (go && w && is_bank) bank <= {wd[0], bank[8:1]};
        if (ctl && we && age == 0 && uds) begin
            if (a[9]) run <= d[8]; else want <= d[8];
        end
        if (chip_reset) bank <= 0;
        if (reset) {want, run, mine, div, age, zage, zack} <= 0;
    end
endmodule
