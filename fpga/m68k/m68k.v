// A 68000 made to be misc16: one 32 bit ALU, registers in LUT RAM, microcode in
// two block RAMs (tools/m68k_ucode.py). It runs from a clock several times
// that of the 68000 it plays: ce is high for one clock in 7, say, and each of
// those is a clock of the 68000.
//
// A microcode step takes two clocks: read the operands, then compute, write
// and choose the next. Bus cycles and pauses take their 68000 time, one after
// the other without gaps, while the steps between them run ahead: a step with
// a bus cycle waits until the last one is over. So the times are those of the
// real chip as long as the steps keep up, which the tests check.
//
// Bus: a cycle takes 4 ce. as is high for the first 3 of them, and longer while
// ack is low at the third; d_in is taken there. Then as is low for one ce.
module m68k (
    input             clk,
    input             reset,
    input             ce,
    output reg [23:1] addr,
    output reg        as = 0,
    output reg        we = 0,
    output reg        uds = 0,
    output reg        lds = 0,
    output reg [15:0] d_out,
    input      [15:0] d_in,
    input             ack,
    input       [2:0] ipl,         // interrupt level, high active
    output            iack,        // one is being taken (autovector)
    output reg        rst_out = 0, // RESET instruction
    output reg        tas = 0      // this write is TAS's: the Mega Drive's memory does not take it
);
`include "ucode.vh"

    // ---- microcode ----
    (* ram_style = "block" *) reg [UW-1:0] rom [0:511];
    initial $readmemh("ucode.hex", rom);
    reg  [UW-1:0] uw;
    wire [3:0] u_a    = uw[3:0];
    wire [3:0] u_b    = uw[7:4];
    wire [1:0] u_bsrc = uw[9:8];
    wire [2:0] u_misc = uw[12:10];
    wire [2:0] u_mod  = uw[15:13];
    wire [1:0] u_k    = uw[17:16];
    wire [7:0] u_lit  = uw[25:18];
    wire [4:0] u_alu  = uw[30:26];
    wire       u_f    = uw[31];
    wire [3:0] u_d    = uw[35:32];
    wire [2:0] u_sz   = uw[38:36];
    wire [3:0] u_bus  = uw[42:39];
    wire       u_at   = uw[43];
    wire       u_wait = uw[44];
    wire [3:0] u_sp   = uw[48:45];
    wire [3:0] u_cond = uw[52:49];
    wire [1:0] u_seq  = uw[54:53];
    wire       u_tf   = uw[55];
    wire [8:0] u_next = uw[64:56];

    // ---- state ----
    reg [15:0] ir = 0, irh = 0, irc = 0, db = 0;    // opcode, the next one, word after it, word read
    reg [31:0] pc = 0, mar = 0;
    reg        s = 1, tr = 0;
    reg [2:0]  im = 7;
    reg        fx = 0, fn = 0, fz = 0, fv = 0, fc = 0;
    reg        tn = 0, tz = 0, tv = 0, tc = 0;      // flags of the last step that computed
    reg [5:0]  cnt = 0;
    reg [15:0] list = 0;
    reg        phase = 0;
    reg [31:0] opa, opb;

    reg  [8:0] ea = 0, ex = 0;
    reg  [1:0] sz = 0;
    reg  [3:0] aop = 0;
    reg        ri = 0;

    // ---- decoding, ahead of time, of the opcode to come ----
    wire [8:0] d_first, d_ea, d_ex;
    wire [1:0] d_sz;
    wire [3:0] d_aop;
    wire       d_ri;
    reg  [8:0] q_first, q_ea, q_ex;
    reg  [1:0] q_sz;
    reg  [3:0] q_aop;
    reg        q_ri;
    m68k_decode decode (.op(irh), .s(s), .first(d_first), .ea(d_ea), .ex(d_ex), .sz(d_sz), .aop(d_aop), .ri(d_ri));
    always @(posedge clk) {q_first, q_ea, q_ex, q_sz, q_aop, q_ri} <= {d_first, d_ea, d_ex, d_sz, d_aop, d_ri};

    // ---- bus state ----
    reg        busy = 0, prog = 0;
    reg [1:0]  bc = 0;
    wire       last  = busy && bc == 3;
    wire       ready = !busy || last;               // what was read is there

    wire is_bus  = u_bus != 0;
    wire is_mem  = u_bus >= B_RD && u_bus <= B_RPF;
    wire is_wr   = u_bus >= B_WRL && u_bus <= B_WRB1;
    wire is_pf   = u_bus == B_PF || u_bus == B_RPF;
    wire is_byte = u_bus == B_WRB1 || ((u_bus == B_RD || u_bus == B_WRL) && sz == 0);

    wire go0 = !phase && (!u_wait || ready);
    wire go1 = phase && (!is_bus || (ce && ready));

    // ---- registers: 0-7 D, 8-14 A, 15 USP, 16 SSP, 17-20 temporaries, 31 zero ----
    reg [3:0] mr;                                   // lowest one in the list
    integer i;
    always @* begin
        mr = 0;
        for (i = 15; i >= 0; i = i - 1) if (list[i]) mr = i;
    end
    wire [3:0] mreg = mr ^ {4{ir[5:3] == 4}};       // -(An) has them the other way round
    function [4:0] areg(input [2:0] n, input sup);
        areg = {n == 7 && sup, {4{!(n == 7 && sup)}} & {1'b1, n}};
    endfunction
    function [4:0] full(input [3:0] n, input sup);
        full = n[3] ? areg(n[2:0], sup) : {1'b0, n};
    endfunction
    function [4:0] sel(input [3:0] x, input [15:0] op, input [3:0] xn, input [3:0] m, input sup);
        case (x)
            R_DX:   sel = {2'b00, op[11:9]};
            R_AX:   sel = areg(op[11:9], sup);
            R_DY:   sel = {2'b00, op[2:0]};
            R_AY:   sel = areg(op[2:0], sup);
            R_SP:   sel = areg(3'd7, sup);
            R_USP:  sel = 15;
            R_AT:   sel = 17;
            R_S:    sel = 18;
            R_T:    sel = 19;
            R_U:    sel = 20;
            R_XN:   sel = full(xn, sup);
            R_MR:   sel = full(m, sup);
            default: sel = 31;
        endcase
    endfunction
    wire [4:0] ra = sel(u_a, ir, irc[15:12], mreg, s);
    wire [4:0] rb = sel(u_b, ir, irc[15:12], mreg, s);
    wire [4:0] rd = sel(u_d, ir, irc[15:12], mreg, s);

    (* ram_style = "distributed" *) reg [7:0]  r0 [0:31];
    (* ram_style = "distributed" *) reg [7:0]  r1 [0:31];
    (* ram_style = "distributed" *) reg [15:0] r2 [0:31];
    initial for (i = 0; i < 32; i = i + 1) begin r0[i] = 0; r1[i] = 0; r2[i] = 0; end

    // ---- first clock: operands ----
    wire [15:0] sr = {tr, 1'b0, s, 2'b00, im, 3'b000, fx, fn, fz, fv, fc};
    reg  [4:0]  ast = 0;                            // read, program: of the access that failed
    wire [31:0] prod;
    reg  [15:0] misc16;
    always @* case (u_misc)
        0:       misc16 = sr;
        1:       misc16 = ir;
        2:       misc16 = {12'h000, ir[11:9] == 0, ir[11:9]};
        3:       misc16 = {10'b0000000010, ir[3:0], 2'b00};
        4:       misc16 = {11'b00000000011, im, 2'b00};
        default: misc16 = {ir[15:5], ast};
    endcase
    wire [31:0] misc = u_misc == 7 ? prod : u_misc == 6 ? mar : {16'h0000, misc16};
    wire [31:0] raw  = u_bsrc == 0 ? {r2[rb], r1[rb], r0[rb]} : u_bsrc == 1 ? {irc, irc}
                     : u_bsrc == 2 ? {db, db} : misc;
    wire ext_w = u_mod == 1 || u_mod == 2 || (u_mod == 3 && !irc[11]) || (u_mod == 4 && sz == 1);
    wire ext_b = u_mod == 2;
    wire [7:0]  b1 = ext_b ? {8{raw[7]}} : raw[15:8];
    reg  a_sp = 0;                                  // A7 stays even: a byte counts as two

    always @(posedge clk) if (go0) begin
        opa  <= u_a == R_PC ? pc : {r2[ra], r1[ra], r0[ra]};
        opb  <= {ext_w ? {16{b1[7]}} : raw[31:16], b1, raw[7:0]};
        a_sp <= ra[4] || ra[3:0] == 15;
    end

    // ---- second clock: compute ----
    wire [1:0]  z  = u_sz == 3 ? sz : u_sz[2] ? 2'd2 : u_sz[1:0];
    wire [4:0]  op = u_alu == 31 ? {1'b0, aop} : u_alu;
    wire [4:0]  bitn = z == 0 ? {2'b00, cnt[2:0]} : cnt[4:0];
    wire [2:0]  step = sz == 2 ? 3'd4 : sz == 1 || a_sp ? 3'd2 : 3'd1;
    reg  [31:0] b;
    always @* case (u_k)
        0:       b = opb;
        1:       b = {24'h000000, u_lit};
        2:       b = {29'h00000000, step};
        default: b = 32'd1 << bitn;
    endcase

    wire is_sub = op == A_SUB || op == A_CMP || op == A_SUBX || op == A_SBCD;
    wire is_x   = op == A_ADDX || op == A_SUBX || op == A_ABCD || op == A_SBCD;
    wire is_add = is_sub || is_x || op == A_ADD;
    wire is_bcd = op == A_ABCD || op == A_SBCD;
    wire cin    = is_x ? fx ^ is_sub : is_sub;
    wire [31:0] bi  = b ^ {32{is_sub}};
    wire [32:0] sum = {1'b0, opa} + {1'b0, bi} + cin;
    // carries into bits 4, 8 and 16 are the carries out below them
    wire c4 = opa[4] ^ bi[4] ^ sum[4], c8 = opa[8] ^ bi[8] ^ sum[8], c16 = opa[16] ^ bi[16] ^ sum[16];

    // decimal: add 6 to a digit that carried or is above 9; or subtract 6 if it borrowed
    wire k3 = is_sub ? !c4 : c4 || sum[3:0] > 9;
    wire k7 = is_sub ? !c8 : c8 || {1'b0, sum[7:0]} + 9'h066 > 9'h0ff;
    wire [7:0] six = {1'b0, k7, k7, 2'b00, k3, k3, 1'b0};
    wire [7:0] dec = is_sub ? sum[7:0] - six : sum[7:0] + six;

    // shifts by one
    wire [1:0] how   = ir[7:6] == 3 ? ir[10:9] : ir[4:3];      // AS LS ROX RO
    wire       left  = ir[8];
    wire       a_msb = z == 0 ? opa[7] : z == 1 ? opa[15] : opa[31];
    wire       s_out = left ? a_msb : opa[0];
    wire       s_in  = how == 0 ? !left && a_msb : how == 1 ? 1'b0 : how == 2 ? fx : s_out;
    wire [31:0] shl  = {opa[30:0], s_in};
    wire [31:0] shr  = {s_in, opa[31:17], z == 1 ? s_in : opa[16], opa[15:9], z == 0 ? s_in : opa[8], opa[7:1]};

    reg cc;
    always @* case (ir[11:9])
        0: cc = 1;
        1: cc = !(fc || fz);
        2: cc = !fc;
        3: cc = !fz;
        4: cc = !fv;
        5: cc = !fn;
        6: cc = fn == fv;
        default: cc = !fz && fn == fv;
    endcase
    wire cond_cc = cc ^ ir[8];

    reg [31:0] res;
    always @* begin
        if (is_bcd)      res = {24'h000000, dec};
        else if (is_add) res = sum[31:0];
        else case (op)
            A_AND, A_BTST: res = opa & b;
            A_OR:    res = opa | b;
            A_EOR:   res = opa ^ b;
            A_NOT:   res = ~b;
            A_ANDN:  res = opa & ~b;
            A_SHIFT: res = left ? shl : shr;
            A_SWAP:  res = {b[15:0], b[31:16]};
            A_PASSA, A_SHI0: res = opa;
            A_SCC:   res = {32{cond_cc}};
            default: res = b;
        endcase
    end
    wire r_n = z == 0 ? res[7] : z == 1 ? res[15] : res[31];
    wire b_n = z == 0 ? bi[7]  : z == 1 ? bi[15]  : bi[31];
    wire z0  = res[7:0] == 0, z1 = res[15:8] == 0, z2 = res[31:16] == 0;
    wire r_z = z0 && (z == 0 || z1) && (z != 2 || z2);
    wire r_c = is_bcd ? k7 || (is_sub ? !sum[7] && dec[7] : sum[7] && !dec[7])
             : is_add ? (z == 0 ? c8 : z == 1 ? c16 : sum[32]) ^ is_sub
             : op == A_SHIFT ? s_out : op == A_SHI0 && how == 2 && fx;
    wire r_v = is_bcd ? (is_sub ? sum[7] && !dec[7] : !sum[7] && dec[7])
             : is_add ? (a_msb ^ r_n) & (b_n ^ r_n)
             : op == A_SHIFT && how == 0 && left && (fv || (a_msb ^ r_n));

    // product, for MULU and MULS
    reg signed [16:0] ma = 0, mb = 0;
    reg signed [33:0] mp = 0;
    always @(posedge clk) begin
        if (go1 && u_sp == P_MULLD) begin
            ma <= {ir[8] & opa[15], opa[15:0]};
            mb <= {ir[8] & opb[15], opb[15:0]};
        end
        mp <= ma * mb;
    end
    assign prod = mp[31:0];

    // ---- the next step ----
    wire irq = ipl > im;
    reg  cond;
    always @* case (u_cond)
        C_LONG:  cond = sz == 2;
        C_CC:    cond = cond_cc;
        C_RI:    cond = ri;
        C_CNT0:  cond = cnt == 0;
        C_CNT1:  cond = cnt == 1;
        C_LE:    cond = list == 0;
        C_TC:    cond = tc;
        C_TZ:    cond = tz;
        C_TN:    cond = tn;
        C_PI:    cond = ir[5:3] == 3;
        C_C4:    cond = cnt[4];
        C_VF:    cond = fv;
        C_TLT:   cond = tn ^ tv;
        C_IRQ:   cond = irq;
        default: cond = 0;
    endcase
    wire [31:0] at    = u_bus == B_PF ? pc : u_at ? res : opa;
    wire        fault = is_mem && !is_byte && at[0];
    reg         faulted = 0;                        // a second one stops it for good
    reg         halted = 0;
    wire        finish = u_seq == 1;
    reg  [8:0]  next;
    always @* case (u_seq)
        1:       next = irq ? U_IRQ : q_first;
        2:       next = ea;
        3:       next = ex;
        default: next = u_next | cond;
    endcase

    always @(posedge clk)
        if (reset || (go1 && !halted)) uw <= rom[reset ? U_RESTART : fault ? U_AERR : next];

    // ---- results ----
    wire [2:0] seg = u_sz == 4 ? 3'b100 : u_sz == 5 ? 3'b010 : z == 0 ? 3'b001 : z == 1 ? 3'b011 : 3'b111;
    wire       wr  = go1 && u_d < R_PC && !halted;
    always @(posedge clk) begin
        if (wr && seg[0]) r0[rd] <= res[7:0];
        if (wr && seg[1]) r1[rd] <= res[15:8];
        if (wr && seg[2]) r2[rd] <= res[31:16];
    end

    assign iack = go1 && u_bus == B_IACK;

    always @(posedge clk) begin
        if (go0) phase <= 1;
        if (go1 && !halted) begin
            phase <= 0;
            if (u_d == R_PC) pc <= res;
            if (u_bus == B_PF) begin
                pc  <= pc + 2;
                irh <= irc;
            end
            if (u_tf) {tn, tz, tv, tc} <= {r_n, r_z, r_v, r_c};
            if (u_f) begin
                if (op == A_BTST) fz <= r_z;
                else begin
                    {fn, fv, fc} <= {r_n, r_v, r_c};
                    fz <= r_z && (fz || !is_x);
                    if ((is_add && op != A_CMP) || (op == A_SHIFT && how != 3)) fx <= r_c;
                end
            end
            case (u_sp)
                P_LDSR:   {tr, s, im, fx, fn, fz, fv, fc} <= {res[15], res[13], res[10:8], res[4:0]};
                P_LDCCR:  {fx, fn, fz, fv, fc} <= res[4:0];
                P_SETS:   begin s <= 1; tr <= 0; sz <= 1; end
                P_LISTLD: list <= res[15:0];
                P_LISTNX: list <= list & (list - 1'b1);
                P_CNTLD:  cnt <= res[5:0];
                P_CNTDEC, P_RESET: cnt <= cnt - 1'b1;
                P_OVF:    {fn, fz, fv, fc} <= 4'b1010;
                P_IMASK:  im <= ipl;
                default: ;
            endcase
            rst_out <= u_sp == P_RESET;
            if (finish) begin
                ir <= irh;
                {ea, ex, sz, aop, ri} <= {q_ea, q_ex, q_sz, q_aop, q_ri};
                faulted <= 0;
            end
            if (fault) begin
                ast     <= {!is_wr, 1'b0, s, is_pf, !is_pf};
                faulted <= 1;
                halted  <= faulted;
            end
        end

        // the bus
        if (ce && busy) begin
            if (bc == 3) busy <= 0;
            else if (bc != 2 || !as || ack) bc <= bc + 1'b1;
            if (bc == 2 && ack) begin
                as <= 0;
                we <= 0;
            end
            if (bc == 2 && as && ack && !we) begin
                if (prog)              irc <= d_in;
                else if (uds && lds)   db  <= d_in;
                else                   db  <= {2{uds ? d_in[15:8] : d_in[7:0]}};
            end
        end
        if (go1 && is_bus && !halted) begin
            busy <= 1;
            bc   <= u_bus == B_I2 ? 2'd2 : 2'd0;
            as   <= is_mem && !fault;
            we   <= is_wr && !fault;
            tas  <= ir[15:6] == 10'b0100101011;
            prog <= is_pf;
            if (is_mem) begin
                mar  <= at;
                addr <= at[23:1];
                uds  <= !is_byte || !at[0];
                lds  <= !is_byte || at[0];
            end
            if (is_wr) d_out <= u_bus == B_WRH ? opb[31:16] : u_bus == B_WRB1 ? {2{opb[15:8]}}
                              : is_byte ? {2{opb[7:0]}} : opb[15:0];
        end

        if (reset) begin
            {phase, busy, as, we, tr, faulted, halted, rst_out} <= 0;
            s  <= 1;
            im <= 7;
            sz <= 1;                                        // the vectors are read in words
        end
    end
endmodule
