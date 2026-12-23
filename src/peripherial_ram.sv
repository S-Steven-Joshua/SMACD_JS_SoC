`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 16.12.2026 14:40:10
// Design Name: 
// Module Name: peripherial_ram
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


module peripherial_ram(
    input logic clk,
    input logic rst,
    input logic wr_en_uart,
    input logic [31:0] data_in_uart,
    input logic read_en,
    input logic [3:0] address,
    output logic [31:0] data_out
    );
    logic [31:0] ram [8:0];
    logic [2:0] uart_counter;
    
    integer i;
    
    always_ff @(posedge clk)
    begin
        if(rst)
        begin
            for(i=0;i<9;i=i+1)
            begin
                ram[i]<=0;
            end
            uart_counter<=0;
        end
        else 
        begin
            if(read_en && !address[3])
                ram[8][address[2:0]]<=1'b0;
            if(wr_en_uart)
            begin
                ram[uart_counter]<=data_in_uart;
                uart_counter<=uart_counter+1'b1;
                ram[8][uart_counter]<='1;
            end
        end  
    end     
    
    always_comb
    begin
        if(read_en)
            data_out=ram[address];
        else
            data_out='0;
    end 
      
                
endmodule
