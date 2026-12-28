// What the menu needs: its program, and the SD card. The 68000 sees this only while the menu runs.
//   000000 the program, 8 KB
//   A15000 a byte to and from the card (SPI), written to start
//   A15002 write: bit 0 selects the card, bit 1 quick (13.5 MHz, else 400 kHz)
//          read:  bit 0 busy, bit 1 the last block was wrong or did not come, bit 2 serial busy
//   A15004 A15006 where in memory (SDRAM) the next block goes
//   A15008 written: take a block from the card: waits for its start, 512 bytes into memory, checks its sum
//   A1500A the cartridge, 6 words one after the other: cart, as loader.v has it
//   A1500C written: start the game
//   A1500E a byte to send over serial, for tests
module boot (
    input             clk,
    input             reset,
    // the 68000: sel for all of a cycle, go in its first clock. q is there two clocks later
    input             go, we, regs,
    input      [12:1] a,
    input      [15:0] d,
    output reg [15:0] q,
    output reg        cart_we = 0,
    output reg        start = 0,
    output reg        tx_send = 0,
    output reg  [7:0] tx_d,
    input             tx_busy,
    // memory, for the blocks
    output reg        mem_req = 0,
    output reg [22:1] mem_a = 0,
    output reg [15:0] mem_d,
    input             mem_ack,
    // the card
    output reg        sd_clk = 0,
    output reg        sd_cs = 1,
    output            sd_mosi,
    input             sd_miso
);
    (* ram_style = "block" *) reg [15:0] rom [0:4095];
    initial $readmemh("menu.hex", rom);
    reg [15:0] rom_q, reg_q;
    wire       wr = go && we && regs;

    // ---- a byte: out on the falling edge, in on the rising one ----
    reg        quick = 0, active = 0, bad = 0;
    reg  [6:0] div = 0;
    reg  [2:0] bits = 0;
    reg  [7:0] out = 8'hff, in = 8'hff;
    reg        byte_in = 0;                                 // in is a new one
    reg        miso = 1;
    wire       half = div == (quick ? 7'd1 : 7'd67);
    assign     sd_mosi = out[7];

    // ---- a block ----
    localparam [1:0] NONE = 0, START = 1, DATA = 2, SUM = 3;
    reg  [1:0]  state = NONE;
    reg  [18:0] n = 0;
    reg  [15:0] crc = 0;
    wire        again = byte_in && state != NONE && !(state == SUM && n == 1) && !(state == START && (n == 19'h7ffff || (in != 8'hff && in != 8'hfe)));
    wire        crc_in = crc[15] ^ miso;
    wire        busy = active || byte_in || state != NONE || mem_req;

    always @(posedge clk) begin
        rom_q   <= rom[a];
        reg_q   <= a[3:1] == 0 ? {8'h00, in} : {13'd0, tx_busy || tx_send, bad, busy};
        q       <= regs ? reg_q : rom_q;
        miso    <= sd_miso;
        cart_we <= wr && a[3:1] == 5;
        start   <= wr && a[3:1] == 6;
        tx_send <= wr && a[3:1] == 7;
        if (wr && a[3:1] == 7) tx_d <= d[7:0];
        if (wr && a[3:1] == 1) {quick, sd_cs} <= {d[1], !d[0]};
        if (wr && a[3:1] == 2) mem_a[22:16] <= d[6:0];
        if (wr && a[3:1] == 3) mem_a[15:1]  <= d[15:1];

        byte_in <= 0;
        if (active) begin
            div <= half ? 7'd0 : div + 1'b1;
            if (half) begin
                sd_clk <= !sd_clk;
                if (sd_clk) begin                           // miso is from one clock ago: the card has 3 of the 4 clocks (55 ns) for its bit
                    in   <= {in[6:0], miso};
                    crc  <= {crc[14:0], 1'b0} ^ (crc_in ? 16'h1021 : 16'h0000);
                    out  <= {out[6:0], 1'b1};
                    bits <= bits + 1'b1;
                    if (bits == 7) begin active <= 0; byte_in <= 1; end
                end
            end
        end
        if ((wr && a[3:1] == 0) || again) begin
            active <= 1;
            div    <= 0;
            out    <= again ? 8'hff : d[7:0];
        end
        if (wr && a[3:1] == 4) begin
            state <= START;
            n     <= 0;
            bad   <= 0;
            active <= 1;
            div   <= 0;
            out   <= 8'hff;
        end

        if (mem_req && mem_ack) begin mem_req <= 0; mem_a <= mem_a + 1'b1; end
        if (byte_in) begin
            n <= n + 1'b1;
            case (state)
                START: begin
                    crc <= 0;
                    if (in == 8'hfe) begin state <= DATA; n <= 0; end
                    else if (in != 8'hff || n == 19'h7ffff) begin state <= NONE; bad <= 1; end
                end
                DATA: begin
                    mem_d <= {mem_d[7:0], in};
                    if (n[0]) mem_req <= 1;
                    if (n == 511) begin state <= SUM; n <= 0; end
                end
                SUM: if (n == 1) begin state <= NONE; bad <= crc != 0; end
                default: ;
            endcase
        end
        if (reset) begin
            {active, byte_in, state, mem_req, quick, sd_clk, bad, div, bits} <= 0;
            sd_cs <= 1;
        end
    end
endmodule
