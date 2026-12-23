`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 23.06.2026 16:46:12
// Design Name: 
// Module Name: bridge
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////


module bridge(
    input logic clk,
    input logic rst,
    input logic [31:0] instr,
    input logic [31:0] addr,//alu result from the sw instruction,
    input logic [31:0] data,//write data rd2
    input logic memwrite,
    output logic dmem_write,
    output logic [31:0] pr_data,
    output logic [31:0] ram_data_out,
    output logic data_sel,
    input logic rx,//chnage
    output logic tx,
    output logic wave,
    output logic wave1,
    output logic wave2
    );
    logic uart_valid;
    logic read_en;
    logic apb_range;
    logic [63:0] data_in;
    logic full;
    logic apb_write;
    assign apb_range=(addr >=32'h4000_0000 && addr<32'h4000_0014);
    assign read_en=((instr[6:0] == 7'h03 && instr[14:12] == 3'b010) && (addr >= 32'h4000_0040 && addr <= 32'h4000_0060));
    assign data_sel=read_en;
    logic master_ready;
    
    always_ff @(posedge clk)
    begin
        if(rst)
            uart_valid<=1'b0;
        else
            uart_valid<=master_ready;
     end
    always_comb
    begin
        dmem_write=0;
        apb_write=0;
        data_in='0;
        if(memwrite)
        begin
            if(apb_range && !full)
                begin
                apb_write=1'b1;
                data_in={addr,data};
                end
            else
                begin
                dmem_write=1'b1;
                end
        end
    end
    
    fifo_master fifo_master1(
                            .clk(clk),
                            .rst(rst),
                            .w_en(apb_write),
                            .data_in(data_in),
                            .full(full),
                            .pr_data(pr_data),
                            .rx(rx),
                            .tx(tx),
                            .master_ready(master_ready),
                            .wave(wave),
                            .wave1(wave1),
                            .wave2(wave2)
                        );
    peripherial_ram ram(
                        .clk(clk),
                        .rst(rst),
                        .wr_en_uart(uart_valid),
                        .data_in_uart(pr_data),
                        .read_en(read_en),
                        .address(addr[5:2]),
                        .data_out(ram_data_out)
                        );
           
endmodule:bridge
