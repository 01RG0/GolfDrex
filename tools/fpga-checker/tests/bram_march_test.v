// Test 2: BRAM integrity — MARCH-C algorithm
// PASS condition: LED on steady after ~2s = all BRAM cells read back correctly
// LED off or blinking = error (check err_addr output on logic analyzer)
// Tests one 18Kb BRAM (2K × 9). Instantiate multiple times for more coverage.

module bram_march_test #(
    parameter CLK_FREQ_HZ  = 100_000_000,
    parameter ADDR_BITS    = 11,          // 2^11 = 2048 addresses
    parameter DATA_BITS    = 8
)(
    input  wire clk,
    input  wire rst_n,
    output reg  led_pass,
    output reg  led_fail,
    output reg  [ADDR_BITS-1:0] err_addr  // first failing address (for logic analyzer)
);
    localparam DEPTH = 1 << ADDR_BITS;

    // Inferred BRAM
    reg [DATA_BITS-1:0] mem [0:DEPTH-1];
    reg [DATA_BITS-1:0] rdata;
    reg                 wen;
    reg [ADDR_BITS-1:0] addr;
    reg [DATA_BITS-1:0] wdata;

    always @(posedge clk) begin
        if (wen) mem[addr] <= wdata;
        rdata <= mem[addr];
    end

    // MARCH-C state machine: W0, R0W1, R1W0, R0W1, R1, W0 passes
    localparam [2:0]
        S_W0   = 0,  // write 0x00 to all
        S_R0W1 = 1,  // read 0x00, write 0xFF
        S_R1W0 = 2,  // read 0xFF, write 0x00
        S_R0W1B= 3,  // read 0x00, write 0xFF (reverse)
        S_R1   = 4,  // read 0xFF, check
        S_W0B  = 5,  // write 0x00 (cleanup)
        S_PASS = 6,
        S_FAIL = 7;

    reg [2:0] state;
    reg       dir;   // 0 = ascending, 1 = descending
    reg       read_phase; // 0 = write cycle, 1 = read-check cycle

    // Registered read takes 1 cycle — pipeline by holding addr
    reg [ADDR_BITS-1:0] check_addr;
    reg [DATA_BITS-1:0] expect;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state      <= S_W0;
            addr       <= 0;
            led_pass   <= 0;
            led_fail   <= 0;
            err_addr   <= 0;
            wen        <= 0;
            read_phase <= 0;
        end else begin
            wen <= 0;
            case (state)
                S_W0: begin
                    wen   <= 1;
                    wdata <= 8'h00;
                    if (addr == DEPTH-1) begin addr <= 0; state <= S_R0W1; end
                    else addr <= addr + 1;
                end
                S_R0W1: begin
                    // Read previous, write 0xFF current
                    if (!read_phase) begin
                        // issue read + write
                        wen        <= 1;
                        wdata      <= 8'hFF;
                        check_addr <= addr;
                        expect     <= 8'h00;
                        read_phase <= 1;
                    end else begin
                        // check rdata (1-cycle latency)
                        if (rdata !== expect) begin
                            state    <= S_FAIL;
                            err_addr <= check_addr;
                        end else if (addr == DEPTH-1) begin
                            addr <= 0; state <= S_R1W0; read_phase <= 0;
                        end else begin
                            addr <= addr + 1; read_phase <= 0;
                        end
                    end
                end
                S_R1W0: begin
                    if (!read_phase) begin
                        wen <= 1; wdata <= 8'h00;
                        check_addr <= addr; expect <= 8'hFF; read_phase <= 1;
                    end else begin
                        if (rdata !== expect) begin state <= S_FAIL; err_addr <= check_addr; end
                        else if (addr == DEPTH-1) begin addr <= DEPTH-1; state <= S_R0W1B; read_phase <= 0; end
                        else begin addr <= addr + 1; read_phase <= 0; end
                    end
                end
                S_R0W1B: begin  // descending
                    if (!read_phase) begin
                        wen <= 1; wdata <= 8'hFF;
                        check_addr <= addr; expect <= 8'h00; read_phase <= 1;
                    end else begin
                        if (rdata !== expect) begin state <= S_FAIL; err_addr <= check_addr; end
                        else if (addr == 0) begin state <= S_R1; addr <= 0; read_phase <= 0; end
                        else begin addr <= addr - 1; read_phase <= 0; end
                    end
                end
                S_R1: begin
                    if (!read_phase) begin
                        check_addr <= addr; expect <= 8'hFF; read_phase <= 1;
                    end else begin
                        if (rdata !== expect) begin state <= S_FAIL; err_addr <= check_addr; end
                        else if (addr == DEPTH-1) begin state <= S_PASS; end
                        else begin addr <= addr + 1; read_phase <= 0; end
                    end
                end
                S_PASS: led_pass <= 1;
                S_FAIL: led_fail <= 1;
            endcase
        end
    end
endmodule
