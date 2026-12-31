# The two steps of a map that are too slow in Python. native.py builds them.
cmake_minimum_required(VERSION 3.16)
project(wayfinder_pipeline CXX)
set(CMAKE_CXX_STANDARD 17)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()

# `brew install libosmium geos`, or `apt install libosmium2-dev libgeos-dev libexpat1-dev`
find_path(OSMIUM osmium/version.hpp REQUIRED)
find_path(PROTOZERO protozero/version.hpp REQUIRED)
find_path(GEOS geos_c.h REQUIRED)
find_library(GEOS_C geos_c REQUIRED)
find_package(EXPAT REQUIRED)
find_package(SQLite3 REQUIRED)
find_package(Threads REQUIRED)
find_package(ZLIB REQUIRED)

# Clipper2 has no package on every system. Its license is Boost's
include(FetchContent)
FetchContent_Declare(clipper2
  URL https://github.com/AngusJohnson/Clipper2/archive/refs/tags/Clipper2_1.5.4.tar.gz
  URL_HASH SHA256=9d8a35a29d04cd1b7b45f542c0ba48015feece1210036ea9e4efaad3140af4b0
  SOURCE_SUBDIR none)
FetchContent_MakeAvailable(clipper2)
set(CLIPPER2 ${clipper2_SOURCE_DIR}/CPP/Clipper2Lib)

add_executable(places places.cpp)
target_include_directories(places PRIVATE ${OSMIUM} ${PROTOZERO} ${GEOS})
target_link_libraries(places ${GEOS_C} EXPAT::EXPAT ZLIB::ZLIB Threads::Threads)

add_executable(cut cut.cpp ${CLIPPER2}/src/clipper.engine.cpp ${CLIPPER2}/src/clipper.rectclip.cpp)
target_include_directories(cut PRIVATE ${PROTOZERO} ${CLIPPER2}/include)
target_link_libraries(cut SQLite::SQLite3 ZLIB::ZLIB)
