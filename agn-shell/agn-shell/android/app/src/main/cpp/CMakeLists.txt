cmake_minimum_required(VERSION 3.22)
project(agn_quickjs)

# 桥接 C 文件编译为共享库，链接 libquickjs.so（来自 jniLibs）
add_library(agn_quickjs_jni SHARED quickjs_jni.c)

# 查找预装的 libquickjs.so（与 jniLibs/arm64-v8a/libquickjs.so 同名）
# 由于 .so 已经在 jniLibs 中，此处只需声明 import target
add_library(quickjs SHARED IMPORTED)
set_target_properties(quickjs PROPERTIES IMPORTED_LOCATION
    ${CMAKE_SOURCE_DIR}/../jniLibs/${ANDROID_ABI}/libquickjs.so)

target_link_libraries(agn_quickjs_jni
    quickjs
    log
    android
)

# 搜索路径
target_include_directories(agn_quickjs_jni PRIVATE ${CMAKE_SOURCE_DIR})