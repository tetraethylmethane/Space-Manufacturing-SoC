// Behavioural stand-in for the SEM controller (simulation only), so that
// sem_campaign and the SEM paths of the firmware can run in Verilator. Off
// unless the simulator gets +sem_model=1; then:
//
//   - initialization for 5,000 clocks after reset, then observation, with a
//     heartbeat pulse every 128 clocks;
//   - Enter Idle (1110...) clears every status pin, Enter Observation
//     (1010...) returns to observation;
//   - an injection command (1100...) in idle raises injection for 200 clocks
//     and records one upset; back in observation each recorded upset is
//     corrected 3,000 clocks later (correction high for 16 clocks);
//   - the monitor command "S" followed by CR, in idle, answers with a short
//     status report whose MF line gives a fixed highest frame address.
//
// Timing, the report's other fields and MF are made up: this checks the
// firmware and sem_if, not the SEM IP. Nothing here is uncorrectable.
module sem_model #(
  parameter logic [31:0] MaxFrame = 32'h0000_1FFF
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  output logic [7:0]  status_o,
  input  logic        inject_strobe_i,
  input  logic [39:0] inject_address_i,
  output logic [7:0]  txdata_o,
  output logic        txwrite_o,
  input  logic        txfull_i,
  input  logic [7:0]  rxdata_i,
  output logic        rxread_o,
  input  logic        rxempty_i
);

  bit enable = 1'b0;
  initial begin
    int unsigned v;
    if ($value$plusargs("sem_model=%d", v)) enable = v != 0;
  end

  typedef enum logic [1:0] {Init, Observe, Idle, Inject} state_e;
  state_e state_q;
  logic [15:0] timer_q, corr_timer_q;
  logic [6:0]  hb_q;
  logic [7:0]  pending_q;
  logic        corr_q;
  logic [4:0]  corr_len_q;
  logic        got_s_q;

  // "SC 02\r\nFC 00\r\nMF xxxxxxxx\r\n"
  localparam logic [4:0] RepLen = 5'd26;
  logic [7:0] report [RepLen];
  function automatic logic [7:0] hexc(logic [3:0] n);
    return n < 4'd10 ? 8'h30 + {4'b0, n} : 8'h37 + {4'b0, n};
  endfunction
  always_comb begin
    report = '{8'h53, 8'h43, 8'h20, 8'h30, 8'h32, 8'h0D, 8'h0A,
               8'h46, 8'h43, 8'h20, 8'h30, 8'h30, 8'h0D, 8'h0A,
               8'h4D, 8'h46, 8'h20, 8'h00, 8'h00, 8'h00, 8'h00,
               8'h00, 8'h00, 8'h00, 8'h00, 8'h0D};
    for (int i = 0; i < 8; i++) report[17 + i] = hexc(MaxFrame[31 - 4*i -: 4]);  // MF value
  end
  logic [4:0] rep_idx_q;
  logic       rep_busy_q;

  assign status_o = !enable ? 8'h00 :
                    {1'b0, 1'b0, state_q == Inject, 1'b0, corr_q,
                     state_q == Observe, state_q == Init, state_q == Observe && hb_q == '0};
  assign rxread_o  = enable && !rxempty_i;
  assign txwrite_o = enable && rep_busy_q && !txfull_i;
  assign txdata_o  = rep_idx_q == RepLen ? 8'h0A : report[rep_idx_q];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q      <= Init;
      timer_q      <= '0;
      corr_timer_q <= '0;
      hb_q         <= '0;
      pending_q    <= '0;
      corr_q       <= 1'b0;
      corr_len_q   <= '0;
      got_s_q      <= 1'b0;
      rep_idx_q    <= '0;
      rep_busy_q   <= 1'b0;
    end else if (enable) begin
      hb_q <= hb_q + 1'b1;
      case (state_q)
        Init: begin
          timer_q <= timer_q + 1'b1;
          if (timer_q == 16'd5000) state_q <= Observe;
        end
        Inject: begin
          timer_q <= timer_q + 1'b1;
          if (timer_q == 16'd200) begin
            state_q   <= Idle;
            pending_q <= pending_q + 1'b1;
          end
        end
        default: ;
      endcase

      if (inject_strobe_i && state_q != Init && state_q != Inject) begin
        case (inject_address_i[39:36])
          4'hE: state_q <= Idle;
          4'hA: begin
            state_q      <= Observe;
            corr_timer_q <= '0;
          end
          4'hC: if (state_q == Idle) begin
            state_q <= Inject;
            timer_q <= '0;
          end
          default: ;
        endcase
      end

      // Corrections, one at a time, in observation.
      if (corr_q) begin
        corr_len_q <= corr_len_q + 1'b1;
        if (corr_len_q == 5'd15) corr_q <= 1'b0;
      end else if (state_q == Observe && pending_q != 0) begin
        corr_timer_q <= corr_timer_q + 1'b1;
        if (corr_timer_q == 16'd3000) begin
          corr_q       <= 1'b1;
          corr_len_q   <= '0;
          corr_timer_q <= '0;
          pending_q    <= pending_q - 1'b1;
        end
      end

      // Monitor: "S" then CR in idle sends the report.
      if (rxread_o) begin
        if (rxdata_i == 8'h0D && got_s_q && state_q == Idle) begin
          rep_busy_q <= 1'b1;
          rep_idx_q  <= '0;
        end
        got_s_q <= rxdata_i == 8'h53;
      end
      if (txwrite_o) begin
        if (rep_idx_q == RepLen) rep_busy_q <= 1'b0;
        else                     rep_idx_q  <= rep_idx_q + 1'b1;
      end
    end
  end

  logic unused_address;
  assign unused_address = ^inject_address_i[35:0];  // only the command is decoded

endmodule
