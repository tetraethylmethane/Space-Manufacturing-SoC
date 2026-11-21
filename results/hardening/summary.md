| | Baseline (SecureIbex=0) | SecureIbex=1 |
|---|---|---|
| LUTs | 11,462 | 17,579 |
| FFs | 9,616 | 13,686 |
| BRAM tiles | 51 | 51 |
| DSPs | 11 | 21 |
| WNS at 50 MHz (ns) | 0.627 | -2.277 |
| Fmax estimate (MHz) | 51.6 | 44.9 |
| On-chip power (W) | 0.304 | 0.329 |

| Block | Baseline (SecureIbex=0) LUTs | Baseline (SecureIbex=0) FFs | SecureIbex=1 LUTs | SecureIbex=1 FFs |
|---|---|---|---|---|
| u_top | 2,855 | 1,369 | 8,818 | 5,338 |
| u_ibex_core | 2,745 | 1,368 | 3,294 | 1,527 |
| u_ibex_lockstep | — | — | 3,476 | 2,598 |
| register_file_i | 109 | 0 | 2,084 | 1,209 |
| u_ram | 44 | 67 | 49 | 67 |
| u_bus | 1,027 | 7 | 1,055 | 7 |
| u_tguard | 420 | 311 | 424 | 311 |
| u_syswdt | 164 | 122 | 171 | 122 |
| u_errcnt | 197 | 169 | 299 | 270 |
| u_wdog | 173 | 116 | 164 | 116 |
| u_qspi | 517 | 793 | 519 | 793 |
| u_cam | 476 | 318 | 479 | 318 |
| u_motion | 1,461 | 772 | 1,457 | 772 |
| u_pwm | 587 | 571 | 586 | 571 |
| u_spi | 549 | 1,102 | 552 | 1,102 |
| u_i2c | 164 | 149 | 166 | 149 |
| u_uart | 950 | 2,138 | 951 | 2,138 |
| u_xadc | 174 | 252 | 158 | 252 |
| u_gpio | 351 | 296 | 350 | 296 |
| u_timer | 119 | 163 | 121 | 163 |
| gen_dm_top.u_dm_top | 1,192 | 892 | 1,191 | 892 |
