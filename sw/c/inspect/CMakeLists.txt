# Layer-inspection networks (doc/model-architecture.md). A static library,
# so only programs that call inspect_run() carry the weights.
add_library(inspect STATIC inspect.c)
target_include_directories(inspect PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}")
