# Peripheral tests. periph_test runs on the board; periph_test_sim relies on
# the Verilator loopbacks and halts the simulator when done.
add_executable(periph_test periph_test/main.c)
target_link_libraries(periph_test common)

add_executable(periph_test_sim periph_test/main.c)
target_link_libraries(periph_test_sim common)
target_compile_definitions(periph_test_sim PRIVATE PERIPH_TEST_SIM)

# Fault-injection workload (util/fault_campaign.py). It prints through the
# simulator control block, which is far faster than the UART, so it links a
# copy of the common library built with SIM_CTRL_OUTPUT.
get_target_property(COMMON_SRCS common SOURCES)
list(TRANSFORM COMMON_SRCS PREPEND "${CMAKE_CURRENT_SOURCE_DIR}/../common/")
add_library(common_simout OBJECT ${COMMON_SRCS})
target_compile_definitions(common_simout PRIVATE SIM_CTRL_OUTPUT)
target_include_directories(common_simout INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/../common")
add_executable(fi_workload fi_workload/main.c)
target_link_libraries(fi_workload common_simout)

# Program reload test (util/run_reload_test.sh): needs its own image in the
# simulated flash.
add_executable(reload_test reload_test/main.c)
target_link_libraries(reload_test common_simout)

# Configuration-memory fault campaign with the SEM controller (board only).
add_executable(sem_campaign sem_campaign/main.c)
target_link_libraries(sem_campaign common)

# Run time of the inspection networks, checked against the integer
# reference (util/run_inspect_bench.sh).
add_executable(inspect_bench inspect_bench/main.c)
target_link_libraries(inspect_bench common_simout inspect)

# Fault-injection workloads for the inspection networks (RQ2): hooks off and
# all hooks on.
add_executable(fi_inspect fi_inspect/main.c)
target_link_libraries(fi_inspect common_simout inspect)
add_executable(fi_inspect_hooks fi_inspect/main.c)
target_link_libraries(fi_inspect_hooks common_simout inspect)
target_compile_definitions(fi_inspect_hooks PRIVATE FI_HOOKS)

# Software in the loop against the printer plant model (sim_printer target,
# util/run_printer_sil.sh).
add_executable(printer_sil printer_sil/main.c)
target_link_libraries(printer_sil common_simout)
