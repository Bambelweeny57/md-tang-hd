// What an opcode needs: where its microcode begins (first), then the operand's
// address or value (ea), then the instruction itself (ex); its size and ALU
// operation. What is not an instruction goes to the illegal exception.
module m68k_decode (
    input      [15:0] op,
    input             s,           // supervisor
    output reg  [8:0] first, ea, ex,
    output reg  [1:0] sz,          // 0 byte, 1 word, 2 long
    output reg  [3:0] aop,
    output            ri           // the source is a register or immediate
);
`include "ucode.vh"
    wire [2:0] mode = op[5:3], rg = op[2:0];
    wire [3:0] idx  = mode == 7 ? {1'b0, 3'd7} + rg : {1'b0, mode};
    wire [8:0] e_rd = {5'b00000, idx}, e_ad = {5'b00001, idx}, e_jp = {5'b00010, idx};
    assign ri = mode < 2 || idx == 11;

    wire m7   = mode == 7;
    wire all  = !(m7 && rg > 4);                   // any addressing mode
    wire data = all && mode != 1;
    wire mem  = mode >= 2 && !(m7 && rg > 1);      // memory that can be written
    wire alt  = mem || mode == 0;                  // or Dn
    wire ctl  = mode == 2 || mode == 5 || mode == 6 || (m7 && rg < 4);
    wire dn   = mode == 0;
    wire [1:0] ss = op[7:6];
    wire l    = op[6];                             // long, in MOVEM, EXT, MOVEP

    reg ok, priv;
    localparam [3:0] ADD = 1, SUB = 2, CMP = 3, AND = 4, OR = 5, EOR = 6, NOT = 7, ANDN = 8,
                     ADDX = 9, SUBX = 10, ABCD = 11, SBCD = 12;

    always @* begin
        ok = 0; priv = 0;
        first = e_rd; ea = e_rd; ex = U_NOP;
        sz = ss; aop = ADD;
        case (op[15:12])
        4'h0:
            if (op[8] && mode == 1) begin
                ok = 1; sz = 0;
                first = op[7] ? (l ? U_MPOL : U_MPOW) : (l ? U_MPIL : U_MPIW);
            end else if (op[8] || op[11:9] == 4) begin
                ok = ss == 0 ? (op[8] ? data : data && idx != 11) : alt;
                sz = 0;
                aop = ss == 1 ? EOR : ss == 2 ? ANDN : OR;
                first = op[8] ? U_BITD : U_BITI;
                ex = dn ? (ss == 0 ? U_BTR : ss == 2 ? U_BCR : U_BMR)
                        : ss != 0 ? U_BMM : idx == 11 ? U_BTI : U_BTM;
                if (op[8] && ss == 0) begin
                    first = dn ? U_BTRD : e_rd;
                    ex = idx == 11 ? U_BTID : U_BTMD;
                end
                if (dn) ea = ex;
            end else begin
                case (op[11:9])
                    0: aop = OR;
                    1: aop = AND;
                    2: aop = SUB;
                    3: aop = ADD;
                    5: aop = EOR;
                    default: aop = CMP;
                endcase
                ok = op[11:9] != 7 && ss != 3 && alt;
                first = U_TI;
                ex = op[11:9] == 6 ? (dn ? U_CMPIR : U_CMPIM) : (dn ? U_ALR : U_ALM);
                if (dn) ea = ex;
                if (idx == 11 && !ss[1] && (op[11:9] == 0 || op[11:9] == 1 || op[11:9] == 5)) begin
                    ok = 1; priv = ss[0];
                    first = U_ISR;
                end
            end
        4'h1, 4'h2, 4'h3: begin
            sz = op[13:12] == 1 ? 2'd0 : op[13:12] == 3 ? 2'd1 : 2'd2;
            ok = all && !(sz == 0 && (mode == 1 || op[8:6] == 1)) && !(op[8:6] == 7 && op[11:9] > 1);
            case (op[8:6])
                0: ex = U_MVD;
                1: ex = U_MVA;
                2: ex = sz[1] ? U_MV2L : U_MV2W;
                3: ex = sz[1] ? U_MV3L : U_MV3W;
                4: ex = sz[1] ? U_MV4L : U_MV4W;
                5: ex = U_MV5;
                6: ex = U_MV6;
                default: ex = op[9] ? U_MV8 : U_MV7;
            endcase
        end
        4'h4:
            if (op[8]) begin
                sz = 1;
                ex = ss[0] ? (mode == 6 || idx == 10 ? U_LEAX : U_LEA) : U_CHK;
                ok = ss == 3 ? ctl : ss == 2 && data;
                if (ss == 3) first = e_ad;
            end else case (op[11:9])
                0, 1, 2, 3:
                    if (ss != 3) begin
                        ok = alt;
                        aop = op[10:9] == 0 ? SUBX : op[10:9] == 1 ? AND : op[10:9] == 2 ? SUB : NOT;
                        ex = dn ? U_UNR : U_UNM;
                    end else begin
                        sz = 1;
                        ok = op[10:9] == 0 ? alt : op[10:9] != 1 && data;
                        priv = op[10:9] == 3;
                        ex = op[10] ? (op[9] ? U_TOSR : U_TOCCR) : dn ? U_SRR : U_SRM;
                        if (dn && !op[10]) first = ex;
                    end
                4: case (ss)
                    0: begin ok = alt; aop = SBCD; ex = dn ? U_NBCDR : U_UNM; end
                    1: begin
                        ok = dn || ctl; first = dn ? U_SWAP : e_ad;
                        ex = mode == 6 || idx == 10 ? U_PEAX : idx == 7 || idx == 8 ? U_PEAA : U_PEA;
                    end
                    default:
                        if (dn) begin ok = 1; first = l ? U_EXTL : U_EXTW; end
                        else begin
                            ok = mem && mode != 3; sz = l ? 2'd2 : 2'd1;
                            first = U_LIST; ea = e_ad;
                            ex = mode == 4 ? (l ? U_MMPL : U_MMPW) : (l ? U_MMOL : U_MMOW);
                        end
                endcase
                5: begin ok = alt; ex = ss == 3 ? U_TASM : U_TST; if (ss == 3) sz = 0;
                    if (ss == 3 && dn) first = U_TASR; end
                6: begin
                    ok = ss[1] && (ctl || mode == 3); sz = l ? 2'd2 : 2'd1;
                    first = U_LIST; ea = e_ad;
                    ex = l ? U_MMIL : U_MMIW;
                end
                7: begin
                    sz = 1;
                    if (ss[1]) begin
                        ok = ctl; first = e_jp;
                        ex = l ? U_JMP : mode == 2 ? U_JSRA : U_JSR;
                    end else if (ss[0]) case (mode)
                        0, 1: begin ok = 1; first = U_TRAP; end
                        2: begin ok = 1; first = U_LINK; end
                        3: begin ok = 1; first = U_UNLK; end
                        4: begin ok = 1; priv = 1; first = U_TOUSP; end
                        5: begin ok = 1; priv = 1; first = U_FRUSP; end
                        6: begin
                            ok = rg != 4; priv = rg == 0 || rg == 2 || rg == 3;
                            case (rg)
                                0: first = U_RESET;
                                1: first = U_NOP;
                                2: first = U_STOP;
                                3: first = U_RTE;
                                5: first = U_RTS;
                                6: first = U_TRAPV;
                                default: first = U_RTR;
                            endcase
                        end
                        default: ;
                    endcase
                end
            endcase
        4'h5:
            if (ss == 3) begin
                sz = 0; ok = mode == 1 || alt;
                ex = U_SCCM;
                if (dn) first = U_SCCR;
                if (mode == 1) first = U_DBCC;
            end else begin
                ok = alt || (mode == 1 && ss != 0);
                aop = op[8] ? SUB : ADD;
                first = U_TQ;
                ex = mode == 1 ? U_ADQA : dn ? U_ALR : U_ALM;
                if (mode < 2) ea = ex;
            end
        4'h6: begin
            ok = 1; sz = 1;
            first = op[11:8] == 1 ? (op[7:0] == 0 ? U_BSRW : U_BSRB) : (op[7:0] == 0 ? U_BCCW : U_BCCB);
        end
        4'h7: begin ok = !op[8]; first = U_MOVEQ; end
        4'h8, 4'hC:
            if (ss == 3) begin
                ok = data; sz = 1;
                ex = op[14] ? (op[8] ? U_MULS : U_MULU) : (op[8] ? U_DIVS : U_DIVU);
            end else if (op[8] && mode < 2) begin
                ok = ss == 0 || (op[14] && (ss == 1 || mode == 1));
                aop = op[14] ? ABCD : SBCD;
                first = ss == 0 ? (mode[0] ? U_XMW : U_BCDR) : ss == 2 ? U_EXGM : mode[0] ? U_EXGA : U_EXGD;
            end else begin
                aop = op[14] ? AND : OR;
                ok = op[8] ? mem : data;
                ex = op[8] ? U_ALM : U_ALD;
                if (op[8]) first = U_TDX;
            end
        4'h9, 4'hD:
            if (ss == 3) begin
                ok = all; sz = op[8] ? 2'd2 : 2'd1;
                aop = op[14] ? ADD : SUB;
                ex = U_ADDA;
            end else if (op[8] && mode < 2) begin
                ok = 1; aop = op[14] ? ADDX : SUBX;
                first = !mode[0] ? U_XR : ss == 2 ? U_XML : U_XMW;
            end else begin
                aop = op[14] ? ADD : SUB;
                ok = op[8] ? mem : all && !(ss == 0 && mode == 1);
                ex = op[8] ? U_ALM : U_ALD;
                if (op[8]) first = U_TDX;
            end
        4'hB:
            if (ss == 3) begin
                ok = all; sz = op[8] ? 2'd2 : 2'd1;
                ex = U_CMPA;
            end else if (!op[8]) begin
                aop = CMP; ok = all && !(ss == 0 && mode == 1);
                ex = U_CMPD;
            end else if (mode == 1) begin
                ok = 1; first = ss == 2 ? U_CMPML : U_CMPMW;
            end else begin
                aop = EOR; ok = alt;
                first = U_TDX;
                ex = dn ? U_ALR : U_ALM;
                if (dn) ea = ex;
            end
        4'hE:
            if (ss == 3) begin
                ok = !op[11] && mem; sz = 1;
                ex = U_SHM;
            end else begin
                ok = 1; ex = U_SHR; ea = U_SHR;
                first = op[5] ? U_BITD : U_SHQ;
            end
        default: ;
        endcase
        if (op[15:12] == 4'hA)      first = U_LINEA;
        else if (op[15:12] == 4'hF) first = U_LINEF;
        else if (!ok)               first = U_ILL;
        else if (priv && !s)        first = U_PRIV;
    end
endmodule
