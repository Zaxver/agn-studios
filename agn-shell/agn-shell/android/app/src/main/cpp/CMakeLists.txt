cmake_minimum_required(VERSION 3.22)
project(agn_quickjs)

# v1.4.32: Only build for arm64-v8a (libquickjs.so only available for this ABI)
if(NOT EXISTS "${CMAKE_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libquickjs.so")
    message(STATUS "Skipping build for ${ANDROID_ABI}: libquickjs.so not found")
    return()
endif()

# Bridge C file compiled as shared library, links libquickjs.so (from jniLibs)
add_library(agn_quickjs_jni SHARED quickjs_jni.c)

# Import pre-installed libquickjs.so
add_library(quickjs SHARED IMPORTED)
set_target_properties(quickjs PROPERTIES IMPORTED_LOCATION
    ${CMAKE_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libquickjs.so)

target_link_libraries(agn_quickjs_jni
    quickjs
    log
    android
)
