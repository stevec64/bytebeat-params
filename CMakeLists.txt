cmake_minimum_required(VERSION 3.18)
project(bytebeat_params LANGUAGES CXX CUDA)

# CUDA settings
set(CMAKE_CUDA_STANDARD 17)
set(CMAKE_CUDA_STANDARD_REQUIRED ON)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# Target RTX 5090 (Blackwell, sm_120)
set(CMAKE_CUDA_ARCHITECTURES 120)

# Allow unsupported compiler (VS 18 with CUDA 13.1)
set(CMAKE_CUDA_FLAGS "${CMAKE_CUDA_FLAGS} -allow-unsupported-compiler")

# Include directories
include_directories(${CMAKE_SOURCE_DIR}/include)

# TensorRT support
option(ENABLE_NEURAL "Enable neural quality scoring with TensorRT" ON)

if(ENABLE_NEURAL)
    if(DEFINED ENV{TENSORRT_ROOT})
        set(TENSORRT_ROOT $ENV{TENSORRT_ROOT})
    elseif(EXISTS "C:/Program Files/NVIDIA GPU Computing Toolkit/TensorRT-10.14")
        set(TENSORRT_ROOT "C:/Program Files/NVIDIA GPU Computing Toolkit/TensorRT-10.14")
    elseif(EXISTS "C:/Program Files/NVIDIA/TensorRT-10")
        file(GLOB TENSORRT_DIRS "C:/Program Files/NVIDIA/TensorRT-10*")
        list(GET TENSORRT_DIRS -1 TENSORRT_ROOT)
    else()
        message(FATAL_ERROR "TensorRT not found. Set TENSORRT_ROOT or install TensorRT SDK.")
    endif()

    message(STATUS "TensorRT found at: ${TENSORRT_ROOT}")

    set(TENSORRT_INCLUDE_DIR "${TENSORRT_ROOT}/include")
    set(TENSORRT_LIB_DIR "${TENSORRT_ROOT}/lib")

    include_directories(${TENSORRT_INCLUDE_DIR})
    link_directories(${TENSORRT_LIB_DIR})

    add_compile_definitions(ENABLE_NEURAL)
endif()

# Core library sources
set(CORE_SOURCES
    src/formula_eval.cu
    src/formula_utils.cu
    src/formula_parser.cu
    src/param_search.cu
    src/param_sweep_kernel.cu
    src/spectral_distance.cu
    src/live_dashboard.cu
)

# Neural sources (conditional)
if(ENABLE_NEURAL)
    set(NEURAL_SOURCES
        src/neural_scorer.cu
    )
else()
    set(NEURAL_SOURCES "")
endif()

# Library target
add_library(params_lib STATIC ${CORE_SOURCES} ${NEURAL_SOURCES})
set_target_properties(params_lib PROPERTIES
    CUDA_SEPARABLE_COMPILATION ON
)

if(ENABLE_NEURAL)
    target_link_libraries(params_lib cufft nvinfer_10)
else()
    target_link_libraries(params_lib cufft)
endif()

# Main executable
add_executable(bytebeat_params src/main.cu)
target_link_libraries(bytebeat_params params_lib)
set_target_properties(bytebeat_params PROPERTIES
    CUDA_SEPARABLE_COMPILATION ON
)
