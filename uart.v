module uart #(
    parameter integer CLOCK_HZ = 50000000,
    parameter integer BAUD_RATE = 115200,
    parameter [7:0] DATA_PORT = 8'hF0,
    parameter [7:0] STATUS_PORT = 8'hF1
) (
    input wire clk,
    input wire reset,
    input wire [7:0] bus_port,
    input wire [7:0] bus_write_data,
    output reg [7:0] bus_read_data,
    input wire bus_read,
    input wire bus_write,
    output wire bus_ready,
    input wire rx,
    output reg tx
);
    localparam integer CLKS_PER_BIT = CLOCK_HZ / BAUD_RATE;
    localparam integer RX_SYNC_LATENCY = 2;
    localparam integer FIFO_DEPTH = 16;
    localparam [1:0] TX_IDLE = 2'd0;
    localparam [1:0] TX_START = 2'd1;
    localparam [1:0] TX_DATA = 2'd2;
    localparam [1:0] TX_STOP = 2'd3;
    localparam [1:0] RX_IDLE = 2'd0;
    localparam [1:0] RX_START = 2'd1;
    localparam [1:0] RX_DATA = 2'd2;
    localparam [1:0] RX_STOP = 2'd3;

    reg [1:0] tx_state;
    reg [31:0] tx_count;
    reg [2:0] tx_bit;
    reg [7:0] tx_shift;
    reg [7:0] tx_fifo [0:FIFO_DEPTH-1];
    reg [3:0] tx_fifo_write_ptr;
    reg [3:0] tx_fifo_read_ptr;
    reg [4:0] tx_fifo_count;
    wire tx_fifo_push;
    wire tx_fifo_pop;

    reg rx_meta;
    reg rx_sync;
    reg [1:0] rx_state;
    reg [31:0] rx_timer;
    reg [2:0] rx_bit;
    reg [7:0] rx_shift;
    reg [7:0] rx_fifo [0:FIFO_DEPTH-1];
    reg [3:0] rx_fifo_write_ptr;
    reg [3:0] rx_fifo_read_ptr;
    reg [4:0] rx_fifo_count;
    reg rx_overflow;
    wire rx_fifo_push;
    wire rx_fifo_pop;
    wire rx_frame_complete;

    assign bus_ready =
        (bus_read && bus_port == DATA_PORT && rx_fifo_count != 0) ||
        (bus_write && bus_port == DATA_PORT &&
         (tx_fifo_count < FIFO_DEPTH || tx_fifo_pop)) ||
        (bus_read && bus_port == STATUS_PORT) ||
        (bus_write && bus_port == STATUS_PORT) ||
        ((bus_read || bus_write) &&
         bus_port != DATA_PORT && bus_port != STATUS_PORT);

    assign tx_fifo_push = bus_write && bus_ready &&
                          bus_port == DATA_PORT;
    assign tx_fifo_pop = tx_state == TX_IDLE && tx_fifo_count != 0;
    assign rx_fifo_pop = bus_read && bus_ready &&
                         bus_port == DATA_PORT;
    assign rx_frame_complete = rx_state == RX_STOP && rx_timer == 0;
    assign rx_fifo_push = rx_frame_complete && rx_sync &&
                          (rx_fifo_count < FIFO_DEPTH || rx_fifo_pop);

    always @* begin
        bus_read_data = 8'h00;
        if (bus_port == DATA_PORT)
            bus_read_data = rx_fifo[rx_fifo_read_ptr];
        else if (bus_port == STATUS_PORT)
            bus_read_data = {5'b00000, rx_overflow,
                             rx_fifo_count != 0, tx_fifo_count < FIFO_DEPTH};
    end

    always @(posedge clk) begin
        if (reset) begin
            tx_fifo_write_ptr <= 4'd0;
            tx_fifo_read_ptr <= 4'd0;
            tx_fifo_count <= 5'd0;
        end else begin
            if (tx_fifo_push) begin
                tx_fifo[tx_fifo_write_ptr] <= bus_write_data;
                tx_fifo_write_ptr <= tx_fifo_write_ptr + 1'b1;
            end
            if (tx_fifo_pop)
                tx_fifo_read_ptr <= tx_fifo_read_ptr + 1'b1;
            case ({tx_fifo_push, tx_fifo_pop})
                2'b10: tx_fifo_count <= tx_fifo_count + 1'b1;
                2'b01: tx_fifo_count <= tx_fifo_count - 1'b1;
                default: tx_fifo_count <= tx_fifo_count;
            endcase
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            rx_fifo_write_ptr <= 4'd0;
            rx_fifo_read_ptr <= 4'd0;
            rx_fifo_count <= 5'd0;
            rx_overflow <= 1'b0;
        end else begin
            if (rx_fifo_push) begin
                rx_fifo[rx_fifo_write_ptr] <= rx_shift;
                rx_fifo_write_ptr <= rx_fifo_write_ptr + 1'b1;
            end
            if (rx_fifo_pop)
                rx_fifo_read_ptr <= rx_fifo_read_ptr + 1'b1;
            case ({rx_fifo_push, rx_fifo_pop})
                2'b10: rx_fifo_count <= rx_fifo_count + 1'b1;
                2'b01: rx_fifo_count <= rx_fifo_count - 1'b1;
                default: rx_fifo_count <= rx_fifo_count;
            endcase
            if (rx_frame_complete && rx_sync &&
                rx_fifo_count == FIFO_DEPTH && !rx_fifo_pop)
                rx_overflow <= 1'b1;
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            tx_state <= TX_IDLE;
            tx_count <= 32'd0;
            tx_bit <= 3'd0;
            tx_shift <= 8'h00;
            tx <= 1'b1;
        end else begin
            case (tx_state)
                TX_IDLE: begin
                    tx <= 1'b1;
                    if (tx_fifo_pop) begin
                        tx_shift <= tx_fifo[tx_fifo_read_ptr];
                        tx_bit <= 3'd0;
                        tx <= 1'b0;
                        tx_count <= CLKS_PER_BIT - 1;
                        tx_state <= TX_START;
                    end
                end
                TX_START: begin
                    if (tx_count == 0) begin
                        tx <= tx_shift[0];
                        tx_shift <= {1'b0, tx_shift[7:1]};
                        tx_count <= CLKS_PER_BIT - 1;
                        tx_state <= TX_DATA;
                    end else begin
                        tx_count <= tx_count - 1'b1;
                    end
                end
                TX_DATA: begin
                    if (tx_count == 0) begin
                        if (tx_bit == 3'd7) begin
                            tx <= 1'b1;
                            tx_count <= CLKS_PER_BIT - 1;
                            tx_state <= TX_STOP;
                        end else begin
                            tx_bit <= tx_bit + 1'b1;
                            tx <= tx_shift[0];
                            tx_shift <= {1'b0, tx_shift[7:1]};
                            tx_count <= CLKS_PER_BIT - 1;
                        end
                    end else begin
                        tx_count <= tx_count - 1'b1;
                    end
                end
                TX_STOP: begin
                    if (tx_count == 0)
                        tx_state <= TX_IDLE;
                    else
                        tx_count <= tx_count - 1'b1;
                end
                default: tx_state <= TX_IDLE;
            endcase
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            rx_meta <= 1'b1;
            rx_sync <= 1'b1;
            rx_state <= RX_IDLE;
            rx_timer <= 32'd0;
            rx_bit <= 3'd0;
            rx_shift <= 8'h00;
        end else begin
            rx_meta <= rx;
            rx_sync <= rx_meta;

            case (rx_state)
                RX_IDLE: begin
                    if (!rx_sync) begin
                        rx_timer <= (CLKS_PER_BIT / 2 > RX_SYNC_LATENCY) ?
                                    (CLKS_PER_BIT / 2) -
                                    RX_SYNC_LATENCY - 1 : 0;
                        rx_state <= RX_START;
                    end
                end
                RX_START: begin
                    if (rx_timer == 0) begin
                        if (!rx_sync) begin
                            rx_timer <= CLKS_PER_BIT - 1;
                            rx_bit <= 3'd0;
                            rx_state <= RX_DATA;
                        end else begin
                            rx_state <= RX_IDLE;
                        end
                    end else begin
                        rx_timer <= rx_timer - 1'b1;
                    end
                end
                RX_DATA: begin
                    if (rx_timer == 0) begin
                        rx_shift <= {rx_sync, rx_shift[7:1]};
                        rx_timer <= CLKS_PER_BIT - 1;
                        if (rx_bit == 3'd7)
                            rx_state <= RX_STOP;
                        else
                            rx_bit <= rx_bit + 1'b1;
                    end else begin
                        rx_timer <= rx_timer - 1'b1;
                    end
                end
                RX_STOP: begin
                    if (rx_timer == 0)
                        rx_state <= RX_IDLE;
                    else
                        rx_timer <= rx_timer - 1'b1;
                end
                default: rx_state <= RX_IDLE;
            endcase
        end
    end

    initial begin
        if (BAUD_RATE <= 0 || CLOCK_HZ < BAUD_RATE ||
            CLKS_PER_BIT < 4)
            $error("UART requires CLOCK_HZ/BAUD_RATE of at least four clocks");
    end
endmodule
