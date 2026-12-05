cmake_minimum_required(VERSION 3.18.1)
project(pcm_convert)

# Le variant debug de l’APK passe sinon -O0. Le dernier -O de la ligne l’emporte.
set(CMAKE_CXX_FLAGS_DEBUG "-g -O3")
set(CMAKE_CXX_FLAGS_RELWITHDEBINFO "-g -O3")

add_library(pcm_convert SHARED pcm_convert.cpp)
target_compile_options(pcm_convert PRIVATE -O3)
target_link_libraries(pcm_convert)
