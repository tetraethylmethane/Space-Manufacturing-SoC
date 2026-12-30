// Register with triple modular redundancy and voting feedback.
//
// Holds Width bits three times. The output is the bit-wise majority of the
// three copies. All three copies load d_i on every clock, and the logic in
// front of d_i reads the voted output, so a copy hit by an upset is outvoted
// on that clock and rewritten with the voted value on the next one: single
// upsets do not accumulate. err_o is high while the copies disagree, which
// for a single upset is one clock.
//
// Only the state is triplicated. The logic that computes d_i is not, so an
// upset in that logic reaches all three copies; that is the usual trade of
// register-level TMR against full triplication.
//
// With Enable = 0 the module is one plain register and err_o is 0, so a
// block can carry the voting behind a build parameter.
//
// The keep and dont_touch attributes stop synthesis from merging the three
// equal copies into one.
module tmr_reg #(
  parameter int unsigned      Width      = 1,
  parameter logic [Width-1:0] ResetValue = '0,
  parameter bit               Enable     = 1'b1
) (
  input  logic             clk_i,
  input  logic             rst_ni,
  input  logic [Width-1:0] d_i,
  output logic [Width-1:0] q_o,
  output logic             err_o
);

  if (Enable) begin : g_tmr
    (* keep = "true", dont_touch = "true" *) logic [Width-1:0] q0;
    (* keep = "true", dont_touch = "true" *) logic [Width-1:0] q1;
    (* keep = "true", dont_touch = "true" *) logic [Width-1:0] q2;

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        q0 <= ResetValue;
        q1 <= ResetValue;
        q2 <= ResetValue;
      end else begin
        q0 <= d_i;
        q1 <= d_i;
        q2 <= d_i;
      end
    end

    assign q_o   = (q0 & q1) | (q1 & q2) | (q0 & q2);
    assign err_o = (q0 != q1) || (q1 != q2);
  end else begin : g_plain
    logic [Width-1:0] q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) q <= ResetValue;
      else         q <= d_i;
    end

    assign q_o   = q;
    assign err_o = 1'b0;
  end

endmodule
