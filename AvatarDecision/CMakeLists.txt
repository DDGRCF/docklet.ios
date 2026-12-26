cmake_minimum_required(VERSION 3.22)
project(docklet_decision LANGUAGES C CXX)
foreach(option BUILD_SHARED_LIBS LLAMA_BUILD_COMMON LLAMA_BUILD_TESTS LLAMA_BUILD_TOOLS
        LLAMA_BUILD_EXAMPLES LLAMA_BUILD_SERVER LLAMA_BUILD_APP GGML_OPENMP GGML_NATIVE
        GGML_LLAMAFILE GGML_BACKEND_DL GGML_CPU_ALL_VARIANTS GGML_METAL GGML_BLAS)
    set(${option} OFF CACHE BOOL "" FORCE)
endforeach()
set(GGML_CPU_ARM_ARCH armv8-a CACHE STRING "" FORCE)
add_subdirectory("${LLAMA_SOURCE}" llama EXCLUDE_FROM_ALL)
add_library(decision STATIC decision.cpp)
target_compile_features(decision PRIVATE cxx_std_17)
target_link_libraries(decision PRIVATE llama)
