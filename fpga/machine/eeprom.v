// The serial memory (24Cxx, I2C) that some cartridges have in place of battery memory. The bytes are in
// the battery memory's place, reached through m_req until m_ack. Model: md-touch4's eeprom.c
module eeprom (
    input             clk,
    input             reset,
    // how this cartridge is wired
    input       [1:0] a_bytes,         // of address: 0: in the first byte (X24C01), 1, 2
    input      [12:0] size,            // bytes - 1
    input       [4:0] page,            // written in one go, - 1
    input       [3:0] scl_at, in_at, out_at,   // bits of the word
    // the 68000's word at 200000. we: for a clock
    input             we, uds, lds,
    input      [15:0] d,
    output     [15:0] q,

    output reg        m_req = 0,
    output reg        m_we = 0,
    output reg [12:0] m_a,
    output reg  [7:0] m_d,
    input       [7:0] m_q,
    input             m_ack
);
    localparam [2:0] IDLE = 0, DEVICE = 1, HIGH = 2, LOW = 3, WRITE = 4, READ = 5;
    reg  [2:0]  state = IDLE;
    reg         scl = 1, sda = 1;                           // as the console holds them
    reg         out = 1;                                    // what we do with SDA: 0 pulls it down
    reg  [3:0]  bits = 0;
    reg  [7:0]  shift = 0;
    reg  [12:0] at = 0;
    reg         reading = 0;                                // this byte is ours to send
    reg  [7:0]  cur = 0;
    assign q = {15'd0, out && sda} << out_at;

    wire scl_n = we && (scl_at[3] ? uds : lds) ? d[scl_at] : scl;
    wire sda_n = we && (in_at[3] ? uds : lds) ? d[in_at] : sda;
    wire [12:0] next = at + 1'b1;
    always @(posedge clk) begin
        if (m_req && m_ack) begin
            m_req <= 0;
            if (!m_we) begin cur <= m_q; out <= m_q[7]; end
        end
        scl <= scl_n;
        sda <= sda_n;
        if (scl && scl_n && sda != sda_n) begin             // SDA only moves while SCL is high to begin or end
            state <= sda_n ? IDLE : DEVICE;
            bits  <= 0;
            out   <= 1;
        end else if (state != IDLE && !scl && scl_n) begin
            if (bits < 8) shift <= {shift[6:0], sda_n};
            else if (state == READ && sda_n) state <= IDLE; // no acknowledge: enough
            bits <= bits + 1'b1;
        end else if (state != IDLE && scl && !scl_n) begin
            out <= 1;
            if (bits == 0) reading <= 0;                    // after the start
            else if (bits == 8) begin
                if (!reading) begin                         // else the console acknowledges
                    out <= 0;
                    case (state)
                        DEVICE:
                            if (a_bytes == 0) begin
                                at    <= shift[7:1] & size[6:0];
                                state <= shift[0] ? READ : WRITE;
                            end else if (shift[7:4] != 10) begin
                                state <= IDLE;
                                out   <= 1;
                            end else if (shift[0]) state <= READ;
                            else begin                      // the upper bits come here
                                at    <= a_bytes == 1 ? {2'b00, shift[3:1], 8'h00} & size : 13'd0;
                                state <= a_bytes == 1 ? LOW : HIGH;
                            end
                        HIGH: begin at <= {shift[4:0], 8'h00} & size; state <= LOW; end
                        LOW:  begin at[7:0] <= shift & size[7:0]; state <= WRITE; end
                        WRITE: begin
                            {m_req, m_we} <= 2'b11;
                            m_a <= at;
                            m_d <= shift;
                            at  <= (at & ~{8'd0, page}) | (next & {8'd0, page});
                        end
                        default: ;
                    endcase
                end
            end else if (bits == 9) begin
                bits    <= 0;
                reading <= state == READ;
                if (state == READ) begin
                    {m_req, m_we} <= 2'b10;
                    m_a <= reading ? next & size : at;
                    if (reading) at <= next & size;
                end
            end else if (reading) out <= cur[7 - bits];
        end
        if (reset) begin
            {scl, sda, out} <= 3'b111;
            {state, bits, reading, m_req} <= 0;
        end
    end
endmodule
