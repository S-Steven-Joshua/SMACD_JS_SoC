`timescale 1ns / 1ps

module bootloader_tb;

    logic clk;
    logic rst;
    logic [7:0] data_in;
    logic write;

    logic ready;
    logic [31:0] data_out;
    logic [4:0] address;
    logic sel;
    logic imem_write;
    logic hold;

    bootloader dut (
        .clk        (clk),
        .rst        (rst),
        .data_in    (data_in),
        .write      (write),
        .ready      (ready),
        .data_out   (data_out),
        .address    (address),
        .sel        (sel),
        .imem_write (imem_write),
        .hold       (hold)
    );

    always #5 clk = ~clk;


    task send_byte(input logic [7:0] data);
    begin
        wait (ready == 1'b1);

        @(negedge clk);
        data_in = data;
        write   = 1'b1;

        @(negedge clk);
        write   = 1'b0;

        wait (ready == 1'b0);
        wait (ready == 1'b1);

        @(negedge clk);
    end
    endtask


    task send_instruction(input logic [31:0] instruction);
    begin
        send_byte(instruction[31:24]);
        send_byte(instruction[23:16]);
        send_byte(instruction[15:8]);
        send_byte(instruction[7:0]);
    end
    endtask


    initial
    begin
        $dumpfile("bootloader_tb.vcd");
        $dumpvars(0, bootloader_tb); 
        clk     = 1'b0;
        rst     = 1'b1;
        data_in = 8'h00;
        write   = 1'b0;

        #20;
        rst = 1'b0;

        wait (ready == 1'b1);

        send_byte(8'd3);

        send_instruction(32'h00A00093);
        send_instruction(32'h01400113);
        send_instruction(32'h002081B3);
        send_instruction(32'h01020813);

        wait (hold == 1'b0);

        #20;

        $display("========================================");
        $display("        BOOTLOADER TEST COMPLETE");
        $display("========================================");
        $display("READY      = %b", ready);
        $display("HOLD       = %b", hold);
        $display("SEL        = %b", sel);
        $display("ADDRESS    = %d", address);
        $display("DATA_OUT   = %h", data_out);
        $display("INSTR_CNT  = %d", dut.instr_counter);
        $display("COUNT      = %d", dut.counter);
        $display("========================================");

        $finish;
    end


    always @(posedge clk)
    begin
        $display(
            "T=%0t STATE=%0d READY=%b WRITE=%b DATA_IN=%h MEM_CNT=%d INSTR_CNT=%d COUNT=%d ADDR=%d DATA_OUT=%h IMEM_WR=%b SEL=%b HOLD=%b",
            $time,
            dut.state,
            ready,
            write,
            data_in,
            dut.mem_counter,
            dut.instr_counter,
            dut.counter,
            address,
            data_out,
            imem_write,
            sel,
            hold
        );
    end

endmodule 

