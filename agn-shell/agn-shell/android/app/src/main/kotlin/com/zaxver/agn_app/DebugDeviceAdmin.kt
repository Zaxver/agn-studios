package com.zaxver.agn_app

import android.app.admin.DeviceAdminReceiver
import android.content.Context
import android.content.Intent

/// v1.3.0：Device Admin 组件 —— Device Owner（Dhizuku/Owner 调试等级）的
/// adb 授权目标（dpm set-device-owner com.zaxver.agn_app/.DebugDeviceAdmin）。
class DebugDeviceAdmin : DeviceAdminReceiver() {
    override fun onEnabled(context: Context, intent: Intent) {}
    override fun onDisabled(context: Context, intent: Intent) {}
}
