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
set_target_properties(quickjs PROPERTIES
    IMPORTED_LOCATION ${CMAKE_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libquickjs.so
    # v1.4.34 修复：libquickjs.so 无 SONAME 时，链接器会把 IMPORTED_LOCATION
    # 的完整路径写进 libagn_quickjs_jni.so 的 DT_NEEDED → 构建机绝对路径硬编码，
    # 设备上 dlopen 必失败（RPATH bug 根因）。设置 SONAME 后链接器在
    # DT_NEEDED 记录 "libquickjs.so"，Android 加载器即可在 APK 内解析。
    SONAME libquickjs.so)

target_link_libraries(agn_quickjs_jni
    quickjs
    log
    android
)
