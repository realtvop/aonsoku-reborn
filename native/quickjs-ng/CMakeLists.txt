cmake_minimum_required(VERSION 3.10)

project(quickjs LANGUAGES C)

add_library(qjs STATIC
    dtoa.c
    libregexp.c
    libunicode.c
    quickjs.c
)

set_target_properties(qjs PROPERTIES
    C_STANDARD 11
    C_STANDARD_REQUIRED ON
    C_EXTENSIONS ON
    C_VISIBILITY_PRESET hidden
)

target_compile_definitions(qjs PRIVATE
    QUICKJS_NG_BUILD
    _GNU_SOURCE
)

target_compile_options(qjs PRIVATE
    -funsigned-char
    -Wno-implicit-fallthrough
    -Wno-sign-compare
    -Wno-missing-field-initializers
    -Wno-unused-parameter
    -Wno-unused-but-set-variable
    -Wno-unused-result
    -Wno-array-bounds
)

target_include_directories(qjs PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}
)

find_package(Threads)
target_link_libraries(qjs PUBLIC
    m
    ${CMAKE_DL_LIBS}
    ${CMAKE_THREAD_LIBS_INIT}
)
