package com.zaxver.agn_app

import android.app.WallpaperManager
import android.content.Context
import android.graphics.Color
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/// v1.4.32 · Android 12+ 壁纸动态取色平台通道（待真机测试）。
///
/// 如实边界：
///  - 只在 API 31+ 且系统确实返回 WallpaperColors 时报告 available=true；
///    取不到 / 抛异常 / 低版本一律返回 available=false + 原因，绝不伪造取色成功。
///  - 返回的是系统壁纸主色 seed，不是 Material You 的 HCT tonal palette；
///    Dart 侧拿到 seed 后复用 v1.4.31 的纯 Dart 近似算法生成 13 档色阶，
///    hct_exact 恒为 false。
///  - 本通道只做「读取」，不改壁纸、不申请权限、不注册监听器，
///    不影响 MainActivity 主流程（注册失败被 try/catch 兜住）。
class DynamicColorChannel(private val context: Context) {
    companion object {
        const val CHANNEL = "agn/dynamic_color"
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "getWallpaperSeed" -> result.success(readWallpaperSeed())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // 绝不让原生异常冒泡成 Flutter 平台异常导致页面崩溃
                result.success(
                    mapOf(
                        "available" to false,
                        "dynamic_from_wallpaper" to false,
                        "api_level" to Build.VERSION.SDK_INT,
                        "reason" to (e.javaClass.simpleName ?: "Unknown"),
                        "hct_exact" to false,
                    )
                )
            }
        }
    }

    private fun readWallpaperSeed(): Map<String, Any?> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            return unavailable("api_below_31")
        }
        return try {
            val wm = WallpaperManager.getInstance(context)
            val colors = wm.getWallpaperColors(WallpaperManager.FLAG_SYSTEM)
                ?: return unavailable("wallpaper_colors_null")
            val primary: Color = colors.primaryColor
            val secondary: Color? = colors.secondaryColor
            val tertiary: Color? = colors.tertiaryColor
            mapOf(
                "available" to true,
                "dynamic_from_wallpaper" to true,
                "api_level" to Build.VERSION.SDK_INT,
                "primary_hex" to hexOf(primary),
                "secondary_hex" to (secondary?.let { hexOf(it) }),
                "tertiary_hex" to (tertiary?.let { hexOf(it) }),
                "color_hints" to (colors.colorHints),
                "source" to "android.wallpaperColors",
                "hct_exact" to false,
                "note" to "真机换壁纸后需重新调用；未注册 OnColorsChangedListener",
            )
        } catch (e: Exception) {
            unavailable("${e.javaClass.simpleName}:${e.message?.take(80) ?: ""}")
        }
    }

    private fun unavailable(reason: String): Map<String, Any?> = mapOf(
        "available" to false,
        "dynamic_from_wallpaper" to false,
        "api_level" to Build.VERSION.SDK_INT,
        "reason" to reason,
        "hct_exact" to false,
        "fallback" to "dart_m3_tonal_palette",
    )

    private fun hexOf(c: Color): String =
        String.format("#%06X", 0xFFFFFF and c.toArgb())
}
