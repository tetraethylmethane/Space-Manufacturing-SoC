// SEM controller for the Boolean Board: the Vivado SEM IP (ip/sem_0, sem
// v4.1: correction by repair, error injection on pins, no classification)
// with the ICAPE2 and FRAME_ECCE2 primitives it needs, wired as in the IP's
// example design. It runs on the system clock. SEM owns ICAP: nothing else
// in the design may use it.
module sem_boolean (
  input  logic        clk_i,
  output logic [7:0]  status_o,   // {uncorr, essential, injection, classification,
                                  //  correction, observation, initialization, heartbeat}
  input  logic        inject_strobe_i,
  input  logic [39:0] inject_address_i,
  output logic [7:0]  monitor_txdata_o,
  output logic        monitor_txwrite_o,
  input  logic        monitor_txfull_i,
  input  logic [7:0]  monitor_rxdata_i,
  output logic        monitor_rxread_o,
  input  logic        monitor_rxempty_i
);

  logic [31:0] icap_o, icap_i;
  logic        icap_csib, icap_rdwrb;
  logic        fecc_crcerr, fecc_eccerr, fecc_eccerrsingle, fecc_syndromevalid;
  logic [12:0] fecc_syndrome;
  logic [25:0] fecc_far;
  logic [4:0]  fecc_synbit;
  logic [6:0]  fecc_synword;

  sem_0 u_sem (
    .status_heartbeat     (status_o[0]),
    .status_initialization(status_o[1]),
    .status_observation   (status_o[2]),
    .status_correction    (status_o[3]),
    .status_classification(status_o[4]),
    .status_injection     (status_o[5]),
    .status_essential     (status_o[6]),
    .status_uncorrectable (status_o[7]),
    .monitor_txdata       (monitor_txdata_o),
    .monitor_txwrite      (monitor_txwrite_o),
    .monitor_txfull       (monitor_txfull_i),
    .monitor_rxdata       (monitor_rxdata_i),
    .monitor_rxread       (monitor_rxread_o),
    .monitor_rxempty      (monitor_rxempty_i),
    .inject_strobe        (inject_strobe_i),
    .inject_address       (inject_address_i),
    .fecc_crcerr          (fecc_crcerr),
    .fecc_eccerr          (fecc_eccerr),
    .fecc_eccerrsingle    (fecc_eccerrsingle),
    .fecc_syndromevalid   (fecc_syndromevalid),
    .fecc_syndrome        (fecc_syndrome),
    .fecc_far             (fecc_far),
    .fecc_synbit          (fecc_synbit),
    .fecc_synword         (fecc_synword),
    .icap_o               (icap_o),
    .icap_i               (icap_i),
    .icap_csib            (icap_csib),
    .icap_rdwrb           (icap_rdwrb),
    .icap_clk             (clk_i),
    .icap_request         (),
    .icap_grant           (1'b1)
  );

  FRAME_ECCE2 #(
    .FRAME_RBT_IN_FILENAME("NONE"),
    .FARSRC               ("EFAR")
  ) u_frame_ecc (
    .CRCERROR      (fecc_crcerr),
    .ECCERROR      (fecc_eccerr),
    .ECCERRORSINGLE(fecc_eccerrsingle),
    .FAR           (fecc_far),
    .SYNBIT        (fecc_synbit),
    .SYNDROME      (fecc_syndrome),
    .SYNDROMEVALID (fecc_syndromevalid),
    .SYNWORD       (fecc_synword)
  );

  ICAPE2 #(
    .DEVICE_ID        (32'hFFFF_FFFF),
    .SIM_CFG_FILE_NAME("NONE"),
    .ICAP_WIDTH       ("X32")
  ) u_icap (
    .O    (icap_o),
    .CLK  (clk_i),
    .CSIB (icap_csib),
    .I    (icap_i),
    .RDWRB(icap_rdwrb)
  );

endmodule
