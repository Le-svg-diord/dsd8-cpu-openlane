(* blackbox *)
module uart #(
    parameter integer CLOCK_HZ    = 50000000,
    parameter integer BAUD_RATE   = 115200,
    parameter [7:0]   DATA_PORT   = 8'hF0,
    parameter [7:0]   STATUS_PORT = 8'hF1
) (
    input  wire       clk,
    input  wire       reset,
    input  wire [7:0] bus_port,
    input  wire       bus_read,
    input  wire       bus_write,
    input  wire [7:0] bus_write_data,
    output wire [7:0] bus_read_data,
    output wire       bus_ready,
    input  wire       rx,
    output wire       tx
);
endmodule
