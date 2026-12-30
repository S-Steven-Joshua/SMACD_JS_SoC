`default_nettype none

module chip_core #(
    parameter NUM_INPUT_PADS = 10,
    parameter NUM_OUTPUT_PADS = 8,
    parameter NUM_BIDIR_PADS = 8,
    parameter NUM_ANALOG_PADS = 8
)(
    input  logic clk,
    input  logic rst_n,

    input  wire [NUM_INPUT_PADS-1:0] input_in,
    output wire [NUM_OUTPUT_PADS-1:0] output_out,

    input  wire [NUM_BIDIR_PADS-1:0] bidir_in,
    output wire [NUM_BIDIR_PADS-1:0] bidir_out,
    output wire [NUM_BIDIR_PADS-1:0] bidir_oe,

    inout  wire [NUM_ANALOG_PADS-1:0] analog
);

    wire tx;
    wire bootloader_ready;
    wire wave;
    wire wave1;
    wire wave2;

    top js_soc (
        .clk              (clk),
        .rst              (~rst_n),
        .rx               (input_in[0]),
        .bootloader_data  (input_in[8:1]),
        .bootloader_write (input_in[9]),
        .tx               (tx),
        .bootloader_ready (bootloader_ready),
        .wave             (wave),
        .wave1            (wave1),
        .wave2            (wave2)
    );

    assign output_out = {
        {(NUM_OUTPUT_PADS-5){1'b0}},
        wave2,
        wave1,
        wave,
        bootloader_ready,
        tx
    };

    assign bidir_oe  = '0;
    assign bidir_out = '0;

    wire unused_inputs;
    assign unused_inputs = ^bidir_in ^ ^analog;

endmodule

`default_nettype wire
