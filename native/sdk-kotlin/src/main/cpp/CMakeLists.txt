cmake_minimum_required(VERSION 3.18)
project(aonsoku_qjs LANGUAGES C)

add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/../../../../quickjs-ng quickjs-ng-build)
set_target_properties(qjs PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(aonsoku_qjs SHARED aonsoku_qjs_jni.c)
target_compile_features(aonsoku_qjs PRIVATE c_std_11)
target_link_options(aonsoku_qjs PRIVATE -Wl,-z,max-page-size=16384)
target_link_libraries(aonsoku_qjs PRIVATE qjs log)
