cmake_minimum_required(VERSION 3.18.1)
project(pcm_convert)

# Le variant debug de l’APK passe sinon -O0. Le dernier -O de la ligne l’emporte.
set(CMAKE_C_FLAGS_DEBUG "-g -O3 -ffp-contract=off")
set(CMAKE_CXX_FLAGS_DEBUG "-g -O3")
set(CMAKE_CXX_FLAGS_RELWITHDEBINFO "-g -O3")

set(PODAVIO_ANALYSIS ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../native/analysis)

add_library(pcm_convert SHARED pcm_convert.cpp ${PODAVIO_ANALYSIS}/analysis.c)
target_include_directories(pcm_convert PRIVATE ${PODAVIO_ANALYSIS})
target_compile_options(pcm_convert PRIVATE -O3 -ffp-contract=off)
target_link_libraries(pcm_convert m)
