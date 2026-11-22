package com.zaxver.agn_app

import android.content.Context
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * v1.4.34 审计 I5（第四十二批）：崩溃通道。
 *
 * - report(String error, String stack)：Dart 层崩溃（runZonedGuarded /
 *   FlutterError.onError）上报 Kotlin 统一落盘（与 JVM 崩溃同一目录）。
 * - list()：列出最近崩溃（文件名时间倒序，新→旧），内容按需懒读。
 * - read(name)：读单个崩溃报告。
 * - clear()：清空崩溃目录。
 * 全部幂等；未知操作回 NOT_IMPLEMENTED。
 */
class CrashChannel(private val context: Context) {

    fun attach(messenger: io.flutter.plugin.common.BinaryMessenger) {
        MethodChannel(messenger, "agn/crash").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "report" -> {
                        val error = call.argument<String>("error") ?: ""
                        val stack = call.argument<String>("stack") ?: ""
                        AgnApplication.writeRawCrash(
                            context, "flutter-main",
                            "Dart crash: $error\n$stack")
                        result.success(true)
                    }
                    "list" -> {
                        val dir = File(context.filesDir, AgnApplication.CRASH_DIR)
                        val files = dir.listFiles { f -> f.name.endsWith(".log") }
                            ?.sortedByDescending { it.name }
                            ?.take(20)
                            ?: emptyList()
                        result.success(files.map {
                            mapOf("name" to it.name, "size" to it.length())
                        })
                    }
                    "read" -> {
                        val name = call.argument<String>("name") ?: ""
                        val dir = File(context.filesDir, AgnApplication.CRASH_DIR)
                        val f = File(dir, name)
                        // 路径穿越防护：只读 crash/ 直系 .log 文件
                        if (f.parentFile?.canonicalPath != dir.canonicalPath ||
                            !f.name.endsWith(".log")) {
                            result.error("INVALID", "bad name", null)
                        } else if (!f.exists()) {
                            result.error("NOT_FOUND", "no such file", null)
                        } else {
                            result.success(f.readText())
                        }
                    }
                    "clear" -> {
                        val dir = File(context.filesDir, AgnApplication.CRASH_DIR)
                        dir.listFiles()?.forEach { it.delete() }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("CRASH_CHANNEL", e.message, null)
            }
        }
    }
}