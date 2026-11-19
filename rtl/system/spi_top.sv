// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

module spi_top #(
  parameter int unsigned ClockFrequency = 50_000_000,
  parameter int unsigned BaudRate       = 12_500_000,
  parameter bit CPOL                    = 0,
  parameter bit CPHA                    = 0,
  parameter int unsigned AddrWidth      = 32,
  parameter int unsigned DataWidth      = 32,
  parameter int unsigned RegAddr        = 12,
  parameter int unsigned NumCs          = 4
) (
    input  logic clk_i,
    input  logic rst_ni,

    input  logic                 device_req_i,
    input  logic [AddrWidth-1:0] device_addr_i,
    input  logic                 device_we_i,
    input  logic [3:0]           device_be_i,
    input  logic [DataWidth-1:0] device_wdata_i,
    output logic                 device_rvalid_o,
    output logic [DataWidth-1:0] device_rdata_o,

    input  logic spi_rx_i,
    output logic spi_tx_o,
    output logic sck_o,
    output logic [NumCs-1:0] cs_no,  // chip selects, active low, set by software

    output logic [7:0] byte_data_o
  );

  localparam logic [RegAddr-1:0] SpiTxReg     = RegAddr'('h0);
  localparam logic [RegAddr-1:0] SpiStatusReg = RegAddr'('h4);
  localparam logic [RegAddr-1:0] SpiRxReg     = RegAddr'('h8);
  localparam logic [RegAddr-1:0] SpiDivReg    = RegAddr'('hC);
  localparam logic [RegAddr-1:0] SpiCsReg     = RegAddr'('h10);



  logic [RegAddr-1:0] reg_addr;

  // Status register read enable
  logic read_status_q, read_status_d;

  // Edge detection for popping FIFO elements.
  logic next_tx_byte_d, next_tx_byte_q;

  logic       tx_fifo_wvalid;
  logic       tx_fifo_rvalid, tx_fifo_rready;
  logic [7:0] tx_fifo_rdata;
  logic       tx_fifo_full, tx_fifo_empty;
  logic [6:0] tx_fifo_depth;

  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      next_tx_byte_q <= '0;
      device_rvalid_o <= '0;
    end else begin
      next_tx_byte_q <= next_tx_byte_d;
      device_rvalid_o <= device_req_i;
    end
  end
  // This is needed because signal arrives in a slower clock.
  assign tx_fifo_rready = next_tx_byte_d && ~next_tx_byte_q;

  // We have 1kB space for SPI related registers, ignore top address bits.
  assign reg_addr = device_addr_i[RegAddr-1:0];

  // SCK half period in clocks (reset: 2, i.e. 12.5 MHz from 50 MHz) and the
  // chip-select pins. Firmware changes the divider only while TX is empty.
  localparam logic [7:0] DivReset = 8'(ClockFrequency / BaudRate / 2);
  logic [7:0]       div_q;
  logic [NumCs-1:0] cs_q;
  logic             read_div_q, read_cs_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      div_q      <= DivReset;
      cs_q       <= '1;
      read_div_q <= 1'b0;
      read_cs_q  <= 1'b0;
    end else begin
      read_div_q <= device_req_i & ~device_we_i & (reg_addr == SpiDivReg);
      read_cs_q  <= device_req_i & ~device_we_i & (reg_addr == SpiCsReg);
      if (device_req_i & device_we_i & device_be_i[0]) begin
        if (reg_addr == SpiDivReg) div_q <= (device_wdata_i[7:0] == '0) ? 8'd1 : device_wdata_i[7:0];
        if (reg_addr == SpiCsReg)  cs_q  <= device_wdata_i[NumCs-1:0];
      end
    end
  end
  assign cs_no = cs_q;

  // FIFO depth signal gives the current valid elements in the FIFO, zero means it's empty.
  // This will be used in software to indicate whenever we see an empty
  assign tx_fifo_empty = (tx_fifo_depth == 0);

  // FIFO push happens when software writes to SpiTxReg
  assign tx_fifo_wvalid = (device_req_i & (reg_addr == SpiTxReg) & device_we_i & device_be_i[0]);

  assign read_status_d = (device_req_i & (reg_addr == SpiStatusReg) & ~device_we_i);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      read_status_q  <= 0;
    end else begin
      read_status_q  <= read_status_d;
    end
  end
  // Last received byte, captured when a transfer ends. RX_VALID (status bit 2)
  // says a byte has arrived since SpiRxReg was last read.
  logic       read_rx_q, read_rx_d;
  logic [7:0] rx_byte, rx_q;
  logic       rx_valid_q;

  assign read_rx_d = (device_req_i & (reg_addr == SpiRxReg) & ~device_we_i);
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      read_rx_q  <= 1'b0;
      rx_q       <= '0;
      rx_valid_q <= 1'b0;
    end else begin
      read_rx_q <= read_rx_d;
      if (tx_fifo_rready) begin
        rx_q       <= rx_byte;
        rx_valid_q <= 1'b1;
      end else if (read_rx_d) begin
        rx_valid_q <= 1'b0;
      end
    end
  end

  always_comb begin
    device_rdata_o = '0;
    if (read_status_q) begin
      device_rdata_o = {(DataWidth-3)'('0), rx_valid_q, tx_fifo_empty, tx_fifo_full};
    end else if (read_rx_q) begin
      device_rdata_o = {(DataWidth-8)'('0), rx_q};
    end else if (read_div_q) begin
      device_rdata_o = {(DataWidth-8)'('0), div_q};
    end else if (read_cs_q) begin
      device_rdata_o = {(DataWidth-NumCs)'('0), cs_q};
    end
  end
  assign byte_data_o = rx_byte;

  prim_fifo_sync #(
    .Width ( 8    ),
    .Pass  ( 1'b0 ),
    .Depth ( 127  )
  ) u_tx_fifo (
    .clk_i (clk_i),
    .rst_ni,
    .clr_i (1'b0),

    .wvalid_i(tx_fifo_wvalid), // FIFO Push
    .wready_o(),
    .wdata_i (device_wdata_i[7:0]),

    .rvalid_o(tx_fifo_rvalid),
    .rready_i(tx_fifo_rready), // FIFO Pop
    .rdata_o (tx_fifo_rdata),

    .full_o (tx_fifo_full),
    .depth_o(tx_fifo_depth),
    .err_o() // Unused
  );

  spi_host #(
    .CPOL           ( CPOL           ),
    .CPHA           ( CPHA           )
  ) u_spi_host (
    .clk_i (clk_i),
    .rst_ni(rst_ni),

    .spi_rx_i(spi_rx_i), // Data received from SPI device
    .spi_tx_o(spi_tx_o), // Data transmitted to SPI device
    .sck_o   (sck_o), // Serial clock output

    .half_period_i(div_q),

    .start_i       (tx_fifo_rvalid), // Starts SPI as long as we have a valid FIFO data.
    .byte_data_i   (tx_fifo_rdata), // 8-bit data, from FIFO possibly
    .byte_data_o   (rx_byte),
    .next_tx_byte_o(next_tx_byte_d) // requests new byte
  );

  // Unused signals.
  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [3:1]                   unused_device_be;
  logic [DataWidth-1-8:0]       unused_device_wdata;

  assign unused_device_addr  = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_device_be    = device_be_i[3:1];
  assign unused_device_wdata = device_wdata_i[DataWidth-1:8];

endmodule
