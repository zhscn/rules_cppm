cmake_minimum_required(VERSION 3.25)
project(storage LANGUAGES C CXX)

# Transaction assertions use dynamic_cast even when USE_RTTI is disabled.
if(NOT USE_RTTI AND CMAKE_BUILD_TYPE STREQUAL "Debug")
  message(FATAL_ERROR "RocksDB transaction assertions require RTTI. Enable RTTI or build in opt mode.")
endif()

add_subdirectory(upstream)

# With libc++, db.h needs the full MultiScan definition before its inline
# make_unique call. Enter the two mutually including headers through db.h.
set_property(SOURCE upstream/db/multi_scan.cc TARGET_DIRECTORY rocksdb
  APPEND PROPERTY COMPILE_OPTIONS -include rocksdb/db.h)
