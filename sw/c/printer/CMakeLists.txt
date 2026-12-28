# Printer firmware. `printer` runs on the board and takes the job from the
# host over the UART. `printer_job_sil` runs the job in jobs/sil_job.gcode
# against the printer model (util/run_printer_job.sh).
set(PRINTER_SRCS main.c gcode.c thermal.c planner.c layer.c fdir.c telemetry.c)

option(PRINTER_CLASSIFIER
       "Run the inspection networks at every layer change, besides the classical check" OFF)

add_executable(printer ${PRINTER_SRCS})
target_link_libraries(printer common)
if(PRINTER_CLASSIFIER)
  target_link_libraries(printer inspect)
  target_compile_definitions(printer PRIVATE PRINTER_CLASSIFIER)
endif()

# The simulation job, compiled in as a string.
set(SIL_JOB "${CMAKE_CURRENT_SOURCE_DIR}/jobs/sil_job.gcode")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${SIL_JOB}")
file(READ "${SIL_JOB}" JOB)
string(REPLACE "\\" "\\\\" JOB "${JOB}")
string(REPLACE "\"" "\\\"" JOB "${JOB}")
string(REPLACE "\n" "\\n\"\n    \"" JOB "${JOB}")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/sil_job.h"
     "// Generated from jobs/sil_job.gcode by CMakeLists.txt.\nstatic const char sil_job[] =\n    \"${JOB}\";\n")

add_executable(printer_job_sil ${PRINTER_SRCS})
target_link_libraries(printer_job_sil common_simout)
target_compile_definitions(printer_job_sil PRIVATE PRINTER_SIL)
target_include_directories(printer_job_sil PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
