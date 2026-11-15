package com.zaxver.agn_app

import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * v1.4.32 · QuickJS-JNI Runtime + Flutter MethodChannel 桥接。
 *
 * - 加载 libagn_quickjs_jni.so（CMake 产物）+ libquickjs.so（jniLibs 预装）
 * - native 方法声明与 quickjs_jni.c 一一对应
 * - MethodChannel 'agn/quickjs'：create / eval / destroy
 * - 每次调用在独立线程执行，避免卡 Flutter UI 线程
 */
class QuickJsRuntime {
    companion object {
        private const val TAG = "AGN-QuickJs"
        private const val CHANNEL = "agn/quickjs"

        init {
            try {
                // 先加载 libquickjs.so，再加载 JNI 桥——避免 RPATH 硬编码导致 dlopen 失败
                try {
                    System.loadLibrary("quickjs")
                    Log.i(TAG, "libquickjs.so pre-loaded")
                } catch (e: UnsatisfiedLinkError) {
                    Log.w(TAG, "libquickjs.so pre-load failed (will retry via JNI): ${e.message}")
                }
                System.loadLibrary("agn_quickjs_jni")
                Log.i(TAG, "libagn_quickjs_jni.so loaded")
            } catch (e: UnsatisfiedLinkError) {
                Log.e(TAG, "Failed to load libagn_quickjs_jni: ${e.message}")
            }
        }

        // JNI 声明（@JvmStatic 须在 companion object 内）
        @JvmStatic external fun nativeCreate(): Long
        @JvmStatic external fun nativeEval(ptr: Long, source: String): String
        @JvmStatic external fun nativeDestroy(ptr: Long)
    }

    private var ptr: Long = 0L

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "create" -> {
                    Thread {
                        try {
                            ptr = nativeCreate()
                            result.success(mapOf("ok" to (ptr != 0L), "ptr" to ptr))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                "eval" -> {
                    val source = call.argument<String>("source") ?: ""
                    Thread {
                        try {
                            if (ptr == 0L) {
                                result.success(mapOf("ok" to false, "error" to "runtime not created"))
                                return@Thread
                            }
                            val res = nativeEval(ptr, source)
                            result.success(mapOf("ok" to true, "result" to res))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                "destroy" -> {
                    Thread {
                        try {
                            if (ptr != 0L) {
                                nativeDestroy(ptr)
                                ptr = 0L
                            }
                            result.success(mapOf("ok" to true))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                "evalOneShot" -> {
                    // 一次性：create → eval → destroy
                    val source = call.argument<String>("source") ?: ""
                    Thread {
                        try {
                            val p = nativeCreate()
                            if (p == 0L) {
                                result.success(mapOf("ok" to false, "error" to "create failed"))
                                return@Thread
                            }
                            val res = nativeEval(p, source)
                            nativeDestroy(p)
                            result.success(mapOf("ok" to true, "result" to res))
                        } catch (e: Exception) {
                            result.success(mapOf("ok" to false, "error" to (e.message ?: "unknown")))
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }


}
