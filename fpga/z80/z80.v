// Z80, our own: small and microcoded (tools/z80_ucode.py), all documented and
// undocumented instructions and flags. ce comes once a T-state, 8 clocks or more
// apart (15 here). Instructions, their T-states and the order of bus cycles are the
// real chip's; within a bus cycle the request comes at its start.
//
// Bus: rd or wr with addr (and io or m1) stay until ack; din is taken with ack.
// No NMI, no BUSREQ: to stop it, hold ce back. In an interrupt the bus reads FF.
module z80 (
    input             clk,
    input             reset,
    input             ce,
    output reg [15:0] addr = 0,
    output reg  [7:0] dout = 0,
    input       [7:0] din,
    output reg        rd = 0,
    output reg        wr = 0,
    output reg        io = 0,
    output reg        m1 = 0,
    input             ack,
    input             int_,            // high active, a level
    output            inta             // for a clock: taken
);
`include "z80_ucode.vh"
    // ---- the step ----
    reg  [34:0] rom [0:511];
    initial $readmemh("z80_ucode.hex", rom);
    reg  [34:0] uw;
    wire        u_jump = uw[0];
    wire        u_end  = uw[1] && !u_jump;
    wire [2:0]  u_idle = uw[4:2];
    wire [5:0]  u_x    = uw[10:5];
    wire [4:0]  u_a    = uw[15:11];
    wire [5:0]  u_b    = uw[21:16];
    wire [4:0]  u_d    = u_jump ? R_NONE : uw[26:22];
    wire [4:0]  u_alu  = uw[31:27];
    wire [2:0]  u_bus  = u_jump ? 3'd0 : uw[34:32];
    wire [4:0]  u_cond = uw[15:11];
    wire [8:0]  u_to   = uw[34:26];

    // ---- state ----
    reg  [7:0] ir = 0, db = 0, dw = 0, f = 8'hff;
    reg  [7:0] opa, opb;
    reg        bx = 0, ba = 0;                              // which bank: BC DE HL, A
    reg  [1:0] xy = 0;                                      // 1: IX, 2: IY for HL
    reg        ind = 0, cb = 0, ed = 0, halt = 0, taking = 0;
    reg        iff1 = 0, iff2 = 0, ei = 0, q = 0, q_n = 0;
    reg  [1:0] im = 0;
    reg        lk = 0, lz = 0;                              // carry and zero of the step before
    reg        phase = 0, busy = 0;
    reg  [3:0] tc = 0;                                      // T-states until the next bus cycle may begin
    reg  [8:0] upc = 0;

    wire needs_db = !u_jump && (u_x == X_IR || u_b == {3'b100, K_DB} || u_b == {3'b100, K_SGN});
    wire start = phase && u_bus != 0 && ce && tc == 0 && !busy;
    wire go    = phase && (u_bus == 0 || start);

    // ---- registers: 0-5 B C D E H L, 7 A, 8-15 the others (14: F'), 16-19 IX IY, 20-29 as named, 31 zero ----
    function [5:0] sel(input [4:0] n, input [7:0] op, input [1:0] i, input m, input [1:0] bank);    // 32: F
        reg [4:0] x;
        reg [2:0] r;
        begin
            x = n;
            r = n == R_R1 ? op[5:3] : op[2:0];
            case (n)
                R_R1, R_R2:     x = r[2:1] == 2 ? (r[0] ? R_LX : R_HX) : r == 6 ? 5'd30 : {2'b00, r};
                R_RPH, R_QPH:   x = op[5:4] == 3 ? (n == R_QPH ? R_A : R_SPH) : op[5:4] == 2 ? R_HX : {2'b00, op[5:4], 1'b0};
                R_RPL, R_QPL:   x = op[5:4] == 3 ? (n == R_QPL ? R_F : R_SPL) : op[5:4] == 2 ? R_LX : {2'b00, op[5:4], 1'b1};
                R_MH:           x = m ? R_W : R_HX;
                R_ML:           x = m ? R_Z : R_LX;
                default: ;
            endcase
            if (x == R_HX || x == R_LX) x = i == 0 ? {4'b0010, x == R_LX} : {3'b100, i[1], x == R_LX};
            sel = x == R_F ? 6'd32 : x == R_F2 ? 6'd14 : x < 6 ? {2'b00, bank[0], x[2:0]} : x == R_A ? {2'b00, bank[1], 3'd7} : {1'b0, x};
        end
    endfunction
    wire [5:0] ra = sel(u_a, ir, xy, ind, {ba, bx});
    wire [5:0] rb = sel(u_b[4:0], ir, xy, ind, {ba, bx});
    wire [5:0] rd_ = sel(u_d, ir, xy, ind, {ba, bx});
    (* ram_style = "distributed" *) reg [7:0] regs [0:31];
    integer k;
    initial for (k = 0; k < 32; k = k + 1) regs[k] = 0;
    wire [7:0] va = ra[5] ? f : regs[ra[4:0]];
    wire [7:0] vb = rb[5] ? f : regs[rb[4:0]];
    reg  [7:0] konst;
    always @* case (u_b[2:0])
        K_DB:    konst = db;
        K_ONE:   konst = 1;
        K_TWO:   konst = 2;
        K_SGN:   konst = {8{db[7]}};
        K_DAAK:  konst = {1'b0, {2{f[0] || va > 8'h99}}, 2'b00, {2{f[4] || va[3:0] > 9}}, 1'b0};
        K_RSTV:  konst = {2'b00, ir[5:3], 3'b000};
        K_C38:   konst = 8'h38;
        default: konst = 8'hff;
    endcase

    // ---- arithmetic ----
    reg        sub, ci;
    reg  [2:0] how;                                         // 0 sum, 1 and, 2 xor, 3 or, 4 the rest
    always @* begin
        sub = 0; ci = 0; how = 0;
        case (u_alu)
            A_ADC:   ci = f[0];
            A_SUB:   sub = 1;
            A_SBC:   begin sub = 1; ci = f[0]; end
            A_ADDL:  ci = lk;
            A_SUBL:  begin sub = 1; ci = lk; end
            A_SUBHF: begin sub = 1; ci = f[4]; end
            A_STEP:  sub = ir[3];
            A_STEPL: begin sub = ir[3]; ci = lk; end
            A_DAA:   sub = f[1];
            A_OP: case (ir[5:3])
                1: ci = f[0];
                2, 7: sub = 1;
                3: begin sub = 1; ci = f[0]; end
                4: how = 1;
                5: how = 2;
                6: how = 3;
                default: ;
            endcase
            A_AND:   how = 1;
            A_XOR:   how = 2;
            A_OR:    how = 3;
            A_ADD, A_ADD7: ;
            default: how = 4;
        endcase
    end
    wire [7:0] bx_ = opb ^ {8{sub}};
    wire [4:0] lo  = opa[3:0] + bx_[3:0] + (ci ^ sub);
    wire [4:0] hi  = opa[7:4] + bx_[7:4] + lo[4];
    wire [7:0] sum = {hi[3:0], lo[3:0]};
    wire       hc  = lo[4] ^ sub, c = hi[4] ^ sub;
    wire       ov  = (opa[7] ^ sum[7]) & (bx_[7] ^ sum[7]);
    wire [7:0] bit_ = 8'd1 << ir[5:3];
    wire       s_in = ir[5:3] == 0 ? opb[7] : ir[5:3] == 1 ? opb[0] : ir[5:4] == 1 ? f[0] : ir[5:3] == 5 ? opb[7] : ir[5:3] == 6;
    reg  [7:0] res;
    always @* begin
        res = opb;
        case (how)
            0: res = sum;
            1: res = opa & opb;
            2: res = opa ^ opb;
            3: res = opa | opb;
            default: case (u_alu)
                A_SH: case (ir[7:6])
                    0: res = ir[3] ? {s_in, opb[7:1]} : {opb[6:0], s_in};
                    1: res = opb & bit_;
                    2: res = opb & ~bit_;
                    3: res = opb | bit_;
                endcase
                A_AND7X: res = {5'd0, opa[2:0]} ^ opb;
                A_NOT:   res = ~opb;
                A_NIB1:  res = {opa[3:0], opb[7:4]};
                A_NIB2:  res = {opa[7:4], opb[3:0]};
                A_NIB3:  res = {opb[3:0], opa[3:0]};
                A_NIB4:  res = {opa[7:4], opb[7:4]};
                default: ;
            endcase
        endcase
        if (u_alu == A_ADD7) res[7] = opa[7];
    end

    // ---- flags: S Z Y H X P N C ----
    wire       zero = res == 0, even = !(^res);
    wire [7:0] szxy = {res[7], zero, res[5], 1'b0, res[3], 3'b000};
    wire       s_out = ir[3] ? opb[0] : opb[7];
    reg  [7:0] fn;
    reg        fw;
    always @* begin
        fw = 1;
        fn = f;
        case (u_x)
            X_ALUF: begin
                fn = szxy;
                if (u_alu == A_OP && ir[5:3] == 7) {fn[5], fn[3]} = {opb[5], opb[3]};
                if (how == 0) {fn[4], fn[2], fn[1], fn[0]} = {hc, ov, sub, c};
                else          {fn[4], fn[2]} = {how == 1, even};
            end
            X_INC:   fn = szxy | {3'b000, hc, 1'b0, ov, sub, f[0]};
            X_SZP:   fn = szxy | {5'd0, even, 1'b0, f[0]};
            X_ROTA:  fn = {f[7:6], res[5], 1'b0, res[3], f[2], 1'b0, s_out};
            X_CBF: case (ir[7:6])
                0: fn = szxy | {5'd0, even, 1'b0, s_out};
                1: fn = {res[7], zero, opa[5], 1'b1, opa[3], zero, 1'b0, f[0]};
                default: fw = 0;
            endcase
            X_ADD16: fn = {f[7:6], res[5], hc, res[3], f[2], 1'b0, c};
            X_ADC16: fn = {res[7], zero && lz, res[5], hc, res[3], ov, sub, c};
            X_CPL:   fn = {f[7:6], res[5], 1'b1, res[3], f[2], 1'b1, f[0]};
            X_SCF:   fn = {f[7:6], res[5] | (f[5] & !q), 1'b0, res[3] | (f[3] & !q), f[2], 2'b01};
            X_CCF:   fn = {f[7:6], res[5] | (f[5] & !q), f[0], res[3] | (f[3] & !q), f[2], 1'b0, !f[0]};
            X_DAAF:  fn = szxy | {3'b000, opa[4] ^ res[4], 1'b0, even, f[1], opb[6]};
            X_LDAI:  fn = szxy | {5'd0, iff2, 1'b0, f[0]};
            X_LDIF:  fn = {f[7:6], res[1], 1'b0, res[3], !lz, 1'b0, f[0]};
            X_CPI1:  fn = {res[7], zero, f[5], hc, f[3], f[2], 1'b1, f[0]};
            X_CPI2:  fn = {f[7:6], res[1], f[4], res[3], !lz, f[1:0]};
            X_XYR:   {fn[5], fn[3]} = {res[5], res[3]};
            X_IO1:   {fn[4], fn[1], fn[0]} = {c, opb[7], c};
            X_IO2:   fn[2] = even;
            X_SZXY:  {fn[7], fn[6], fn[5], fn[3]} = {res[7], zero, res[5], res[3]};
            X_IOH:   fn[4] = hc;
            X_IOP:   fn[2] = f[2] ^ !even;
            default: fw = 0;
        endcase
    end

    // ---- the next step ----
    wire [3:0] ccs = {f[7], f[2], f[0], f[6]};
    wire cc  = ccs[ir[5:4]] == ir[3];
    wire jcc = !ir[5] || (ir[4] ? f[0] : f[6]) == ir[3];
    reg  cond;
    always @* case (u_cond)
        C_HALT:  cond = halt;
        C_CC:    cond = cc || ir[0];
        C_JRCC:  cond = jcc;
        C_LZ:    cond = lz;
        C_IND:   cond = ind;
        C_I36:   cond = ir == 8'h36;
        C_BIT:   cond = ir[7:6] == 1;
        C_RPT:   cond = ir[4] && f[2];
        C_RPTC:  cond = ir[4] && f[2] && !f[6];
        C_RPTIO: cond = ir[4] && !f[6];
        C_IOOP:  cond = ir[1];
        C_INT2:  cond = taking && im == 2;
        C_FC:    cond = f[0];
        C_FN:    cond = f[1];
        default: cond = 1;
    endcase

    // where an opcode begins
    reg  [8:0] first;
    wire       mem = ir[7:6] == 0 ? ir[5:3] == 6 && (ir[2:0] == 4 || ir[2:0] == 5 || ir[2:0] == 6)
                   : ir[7:6] == 1 ? (ir[5:3] == 6) != (ir[2:0] == 6) : ir[7:6] == 2 && ir[2:0] == 6;
    always @* begin
        first = U_NOP;
        if (cb) first = ir[2:0] == 6 ? U_CBM : U_CBR;
        else if (ed) begin
            if (ir[7:6] == 1) case (ir[2:0])
                0: first = U_INRC;
                1: first = ir[5:3] == 6 ? U_OUTC0 : U_OUTCR;
                2: first = ir[3] ? U_ADCHL : U_SBCHL;
                3: first = ir[3] ? U_LDRRNNM : U_LDNNRR;
                4: first = U_NEG;
                5: first = U_RETN;
                6: first = U_IM;
                7: case (ir[5:3])
                    0: first = U_LDIA;
                    1: first = U_LDRA;
                    2: first = U_LDAI;
                    3: first = U_LDAR;
                    4: first = U_RRD;
                    5: first = U_RLD;
                    default: ;
                endcase
            endcase else if (ir[7:5] == 3'b101 && !ir[2]) case (ir[1:0])
                0: first = U_LDI;
                1: first = U_CPI;
                2: first = U_INI;
                3: first = U_OUTI;
            endcase
        end else if (xy != 0 && ir == 8'hCB) first = U_XYCB;
        else if (xy != 0 && mem) first = U_IDX;
        else case (ir[7:6])
            0: case (ir[2:0])
                0: first = ir[5] || ir[5:3] == 3 ? U_JR : ir[5:3] == 0 ? U_NOP : ir[5:3] == 1 ? U_EXAF : U_DJNZ;
                1: first = ir[3] ? U_ADDHL : U_LDRRNN;
                2: case (ir[5:3])
                    0, 2: first = U_LDRPA;
                    1, 3: first = U_LDARP;
                    4: first = U_LDNNRR;
                    5: first = U_LDRRNNM;
                    6: first = U_LDNNA;
                    7: first = U_LDANN;
                endcase
                3: first = ir[3] ? U_DECRR : U_INCRR;
                4: first = ir[5:3] == 6 ? U_INCM : U_INCR;
                5: first = ir[5:3] == 6 ? U_DECM : U_DECR;
                6: first = ir[5:3] == 6 ? U_LDMN : U_LDRN;
                7: first = !ir[5] ? U_ROTA : ir[4:3] == 0 ? U_DAA : ir[4:3] == 1 ? U_CPL : ir[4:3] == 2 ? U_SCF : U_CCF;
            endcase
            1: first = ir == 8'h76 ? U_HALT : ir[2:0] == 6 ? U_LDRM : ir[5:3] == 6 ? U_LDMR : U_LDRR;
            2: first = ir[2:0] == 6 ? U_ALUM : U_ALUR;
            3: case (ir[2:0])
                0: first = U_RETCC;
                1: first = !ir[3] ? U_POP : ir[5:4] == 0 ? U_RET : ir[5:4] == 1 ? U_EXX : ir[5:4] == 2 ? U_JPHL : U_LDSPHL;
                2: first = U_JP;
                3: case (ir[5:3])
                    0: first = U_JP;
                    1: first = U_PCB;
                    2: first = U_OUTNA;
                    3: first = U_INAN;
                    4: first = U_EXSP;
                    5: first = U_EXDEHL;
                    6: first = U_DI;
                    7: first = U_EI;
                endcase
                4: first = U_CALL;
                5: first = !ir[3] ? U_PUSH : ir[5:4] == 0 ? U_CALL : ir[5:4] == 1 ? U_PDD : ir[5:4] == 2 ? U_PED : U_PFD;
                6: first = U_ALUN;
                7: first = U_RST;
            endcase
        endcase
    end
    // an opcode is decoded a step after it came
    wire       take = u_end && int_ && iff1 && !ei && u_x != X_EI && u_x != X_DI;
    wire [8:0] next = u_end ? (take ? U_INT : U_FETCH)
                    : u_jump && u_cond == C_DISP ? first
                    : u_jump && cond ? u_to : upc + 1'b1;
    wire       fin = go && u_end;                           // an instruction is over
    assign     inta = go && u_x == X_INTA;
    wire       step = reset || go;
    wire [8:0] at   = reset ? U_RESET : next;
    always @(posedge clk) if (step) begin
        uw  <= rom[at];
        upc <= at;
    end

    wire no_write = u_d == R_NONE || u_jump || (u_alu == A_SH && u_x == X_CBF && ir[7:6] == 1 && u_d == R_R2)
                  || (u_alu == A_OP && ir[5:3] == 7);
    always @(posedge clk) if (go && !no_write && !rd_[5] && u_d != R_DW) regs[rd_[4:0]] <= res;

    always @(posedge clk) begin
        if (!phase && !(needs_db && busy)) phase <= 1;
        if (go) phase <= 0;
        opa <= va;
        opb <= u_b[5] ? konst : vb;

        // time, and the bus
        tc <= (start ? (u_bus == B_M1 || u_bus == B_IN || u_bus == B_OUT ? 4'd3 : 4'd2) : ce && tc != 0 ? tc - 1'b1 : tc)
            + (go ? u_idle : 3'd0);
        if (busy && ack) begin
            busy <= 0;
            {rd, wr, io, m1} <= 0;
            if (rd) db <= din;
        end
        if (start) begin
            busy <= 1;
            addr <= {opa, opb};
            dout <= dw;
            rd   <= u_bus == B_M1 || u_bus == B_RD || u_bus == B_IN;
            wr   <= u_bus == B_WR || u_bus == B_OUT;
            io   <= u_bus == B_IN || u_bus == B_OUT;
            m1   <= u_bus == B_M1;
        end

        if (go) begin
            if (!u_jump) begin
                lk <= c;
                lz <= zero;
                if (u_d == R_DW) dw <= res;
                if (rd_[5] && !no_write) f <= res;
            end
            if (fw) begin f <= fn; q_n <= 1; end
            case (u_x)
                X_IR:    ir <= db;
                X_SETCB: cb <= 1;
                X_SETED: begin ed <= 1; xy <= 0; end
                X_SETIX: begin xy <= 1; q <= 0; end
                X_SETIY: begin xy <= 2; q <= 0; end
                X_IND:   begin xy <= 0; ind <= 1; end
                X_EXX:   bx <= !bx;
                X_EXAF:  ba <= !ba;
                X_HALT:  halt <= 1;
                X_EI:    {iff1, iff2} <= 2'b11;
                X_DI:    {iff1, iff2} <= 2'b00;
                X_IMSET: im <= ir[4] ? {ir[3], !ir[3]} : 2'd0;
                X_RETN:  iff1 <= iff2;
                X_INTA:  begin {iff1, iff2, halt} <= 0; taking <= 1; end
                default: ;
            endcase
            if (u_end) begin
                {cb, ed, xy, ind, taking} <= 0;
                q     <= fw || q_n;
                q_n   <= 0;
                ei    <= u_x == X_EI;
                if (take) begin
                    q <= 0;
                    if (u_x == X_LDAI) f[2] <= 0;
                end
            end
        end
        if (reset) begin
            {phase, busy, rd, wr, io, m1, cb, ed, xy, ind, halt, taking, iff1, iff2, ei, q, q_n, im, tc, bx, ba} <= 0;
        end
    end
endmodule
