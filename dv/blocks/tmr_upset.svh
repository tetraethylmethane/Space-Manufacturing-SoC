// Upsets for the block testbenches built with Tmr = 1.
//
// `TMR_FLIP(inst) flips one random bit of one random copy of a tmr_reg
// instance, on the falling clock edge as fault_inject.sv does. The including
// testbench calls it from its upset process and checks that tmr_err_o rises
// at once and is low again one clock later, while all its functional checks
// keep passing: the vote has to hide every flip.

int unsigned tmr_flips = 0;
int unsigned tmr_pick;  // drawn once: a case on $urandom draws again per item

`define TMR_FLIP(INST) \
  begin \
    int unsigned k_, c_; \
    k_ = $urandom % $bits(INST.q_o); \
    c_ = $urandom % 3; \
    case (c_) \
      0:       INST.g_tmr.q0[k_] <= ~INST.g_tmr.q0[k_]; \
      1:       INST.g_tmr.q1[k_] <= ~INST.g_tmr.q1[k_]; \
      default: INST.g_tmr.q2[k_] <= ~INST.g_tmr.q2[k_]; \
    endcase \
    tmr_flips++; \
  end

// One upset process: every clock, check the copies agree again, then with
// probability 1/PERIOD flip a bit in one of the instances CASES picks from
// (a case body over $urandom % NCASES), and check the flip is flagged.
`define TMR_UPSETS(ERR, PERIOD, NCASES, CASES) \
  always @(negedge clk) begin \
    if (rst_n) begin \
      check(!(ERR), "tmr copies still disagree one clock after an upset"); \
      if ($urandom % (PERIOD) == 0) begin \
        tmr_pick = $urandom % (NCASES); \
        case (tmr_pick) \
          CASES \
        endcase \
        #1; \
        check(ERR, "upset in a tmr copy not flagged"); \
      end \
    end \
  end
