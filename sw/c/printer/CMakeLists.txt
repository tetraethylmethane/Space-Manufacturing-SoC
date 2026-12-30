# Printer firmware. `printer` runs on the board and takes the job from the
# host over the UART. `printer_job_sil` runs the job in jobs/sil_job.gcode
# against the printer model (util/run_printer_job.sh); `printer_fi` runs
# jobs/fi_job.gcode for the fault campaign (util/fault_campaign.py) and
# `printer_fi4` the four-layer jobs/fi_job4.gcode for the campaign over whole
# jobs;
# `printer_step_sil` runs jobs/step_job.gcode, a hot-end set-point step
# (util/run_printer_step.sh), and `printer_motor_sil` jobs/motor_job.gcode,
# the motor bench test's sequence (util/run_printer_motor.sh).
set(PRINTER_SRCS main.c gcode.c thermal.c planner.c layer.c fdir.c telemetry.c)

option(PRINTER_CLASSIFIER
       "Run the inspection networks at every layer change, besides the classical check" OFF)

add_executable(printer ${PRINTER_SRCS})
target_link_libraries(printer common)
if(PRINTER_CLASSIFIER)
  target_link_libraries(printer inspect)
  target_compile_definitions(printer PRIVATE PRINTER_CLASSIFIER)
endif()

# A job compiled in as a string: <dir>/sil_job.h from <gcode>.
function(printer_job gcode dir)
  set(src "${CMAKE_CURRENT_SOURCE_DIR}/jobs/${gcode}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${src}")
  file(READ "${src}" JOB)
  string(REPLACE "\\" "\\\\" JOB "${JOB}")
  string(REPLACE "\"" "\\\"" JOB "${JOB}")
  string(REPLACE "\n" "\\n\"\n    \"" JOB "${JOB}")
  file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/${dir}/sil_job.h"
       "// Generated from jobs/${gcode} by CMakeLists.txt.\nstatic const char sil_job[] =\n    \"${JOB}\";\n")
endfunction()
printer_job(sil_job.gcode sil)
printer_job(fi_job.gcode fi)
printer_job(fi_job4.gcode fi4)
printer_job(step_job.gcode step)
printer_job(motor_job.gcode motor)

add_executable(printer_job_sil ${PRINTER_SRCS})
target_link_libraries(printer_job_sil common_simout)
target_compile_definitions(printer_job_sil PRIVATE PRINTER_SIL)
target_include_directories(printer_job_sil PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/sil")

add_executable(printer_step_sil ${PRINTER_SRCS})
target_link_libraries(printer_step_sil common_simout)
target_compile_definitions(printer_step_sil PRIVATE PRINTER_SIL)
target_include_directories(printer_step_sil PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/step")

add_executable(printer_motor_sil ${PRINTER_SRCS})
target_link_libraries(printer_motor_sil common_simout)
target_compile_definitions(printer_motor_sil PRIVATE PRINTER_SIL)
target_include_directories(printer_motor_sil PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/motor")

add_executable(printer_fi ${PRINTER_SRCS})
target_link_libraries(printer_fi common_simout)
target_compile_definitions(printer_fi PRIVATE PRINTER_SIL PRINTER_FI)
target_include_directories(printer_fi PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/fi")

add_executable(printer_fi4 ${PRINTER_SRCS})
target_link_libraries(printer_fi4 common_simout)
target_compile_definitions(printer_fi4 PRIVATE PRINTER_SIL PRINTER_FI)
target_include_directories(printer_fi4 PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/fi4")
if(PRINTER_CLASSIFIER)
  # With the trained networks: the learned verdict beside the classical one,
  # so the campaign measures decision errors of the classifier (RQ2).
  target_link_libraries(printer_fi4 inspect)
  target_compile_definitions(printer_fi4 PRIVATE PRINTER_CLASSIFIER)
endif()
