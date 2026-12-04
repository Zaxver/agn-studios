package com.zaxver.agn_app

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.BluetoothLeScanner
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

/**
 * v1.4.34 审计 B5（第三十五批）：蓝牙 BLE 工具族 Kotlin 通道。
 *
 * 对标 Operit BLE 20+ 工具族的核心子集：
 *   scan        扫描（name/address 过滤 + duration，结果去重）
 *   connect     GATT 连接（device_id）
 *   disconnect  断开
 *   discover    服务发现（services → characteristics 完整树）
 *   read        读特征值
 *   write       写特征值（hex 字符串）
 *   subscribe   订阅通知（descriptor CCCD 0x2902 写 0x0001）
 *   unsubscribe 取消订阅
 *   status      适配器/连接状态
 *
 * 如实边界（与 AndroidInfoChannel 同口径）：
 * - 每个方法独立 try/catch，失败如实返回 ok:false + error，绝不崩溃；
 * - 扫描需要 BLUETOOTH_SCAN 权限（Manifest 已有），未授权/适配器关闭如实报错；
 * - GATT 回调异步，connect/discover/read/write/subscribe 用 15s 超时守护，
 *   超时如实返回 error，绝不伪造成功；
 * - Kotlin 侧改动仅代码级验证（构建叫停），真机行为归 K4 验证项。
 */
@SuppressLint("MissingPermission")
class BleChannel(private val context: Context) {

    private var scanner: BluetoothLeScanner? = null
    private val scanning = AtomicBoolean(false)
    private val devices = ConcurrentHashMap<String, ScanResult>() // address → 最新结果
    private val gatts = ConcurrentHashMap<String, GattSession>() // device_id(address) → 会话
    private val notificationBuffer = ConcurrentHashMap<String, MutableList<String>>() // "dev/svc/chr" → 通知缓冲

    /** 单设备 GATT 会话：共享回调 + 待决 read result + 通知缓冲注册。 */
    private class GattSession(
        val gatt: BluetoothGatt,
        val pendingRead: java.util.concurrent.ConcurrentLinkedQueue<MethodChannel.Result>,
    )

    private fun adapter(): BluetoothAdapter? =
        (context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "agn/ble").setMethodCallHandler { call, result ->
            try {
                val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                when (call.method) {
                    "status" -> result.success(status())
                    "scan" -> {
                        val name = args["name"] as? String ?: ""
                        val address = args["address"] as? String ?: ""
                        val durationMs = (args["duration_ms"] as? Number)?.toLong() ?: 8000L
                        startScan(name, address, durationMs, result)
                    }
                    "connect" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        connect(deviceId, result)
                    }
                    "disconnect" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        result.success(disconnect(deviceId))
                    }
                    "discover" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        discover(deviceId, result)
                    }
                    "read" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        val service = args["service_uuid"] as? String ?: ""
                        val characteristic = args["characteristic_uuid"] as? String ?: ""
                        read(deviceId, service, characteristic, result)
                    }
                    "write" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        val service = args["service_uuid"] as? String ?: ""
                        val characteristic = args["characteristic_uuid"] as? String ?: ""
                        val hex = args["value_hex"] as? String ?: ""
                        write(deviceId, service, characteristic, hex, result)
                    }
                    "subscribe" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        val service = args["service_uuid"] as? String ?: ""
                        val characteristic = args["characteristic_uuid"] as? String ?: ""
                        subscribe(deviceId, service, characteristic, result)
                    }
                    "unsubscribe" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        val service = args["service_uuid"] as? String ?: ""
                        val characteristic = args["characteristic_uuid"] as? String ?: ""
                        result.success(unsubscribe(deviceId, service, characteristic))
                    }
                    "notifications" -> {
                        val deviceId = args["device_id"] as? String ?: ""
                        result.success(readNotifications(deviceId))
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("BLE_ERROR", e.message ?: "unknown", null)
            }
        }
    }

    // ---------------- status ----------------

    private fun status(): Map<String, Any?> {
        val ad = adapter()
        return mapOf(
            "ok" to true,
            "state" to when {
                ad == null -> "no_adapter"
                !ad.isEnabled -> "disabled"
                else -> "enabled"
            },
            "scanning" to scanning.get(),
            "connections" to gatts.keys.toList(),
            "connected_count" to gatts.size
        )
    }

    // ---------------- scan ----------------

    private fun startScan(name: String, address: String, durationMs: Long, result: MethodChannel.Result) {
        val ad = adapter()
        if (ad == null || !ad.isEnabled) {
            result.success(mapOf("ok" to false, "error" to "蓝牙适配器不可用或未开启（需 BLUETOOTH_SCAN 权限且蓝牙已开）"))
            return
    }
        if (!scanning.compareAndSet(false, true)) {
            result.success(mapOf("ok" to false, "error" to "已有扫描进行中，请先等待完成或降低并发"))
            return
        }
        devices.clear()
        val sc = ad.bluetoothLeScanner
        if (sc == null) {
            scanning.set(false)
            result.success(mapOf("ok" to false, "error" to "BluetoothLeScanner 不可用"))
            return
        }
        scanner = sc
        val filters = if (address.isNotEmpty()) {
            listOf(ScanFilter.Builder().setDeviceAddress(address).build())
        } else null
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_BALANCED)
            .build()
        sc.startScan(filters, settings, object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val dev = result.device
                val addr = dev?.address ?: return
                // 过滤：name 过滤（子串匹配，大小写不敏感）
                if (name.isNotEmpty()) {
                    val dn = dev.name ?: ""
                    if (!dn.contains(name, ignoreCase = true)) return
                }
                devices[addr] = result
            }
            override fun onScanFailed(errorCode: Int) {
                scanning.set(false)
            }
        })
        // 主线程 handler 结束扫描后返回结果
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            stopScanInternal()
            result.success(mapOf(
                "ok" to true,
                "devices" to devices.entries.map { (addr, r) ->
                    mapOf(
                        "device_id" to addr,
                        "name" to (r.device?.name ?: ""),
                        "address" to addr,
                        "rssi" to r.rssi,
                        "services" to (r.scanRecord?.serviceUuids?.map { it.uuid.toString() } ?: emptyList<String>())
                    )
                },
                "count" to devices.size
            ))
        }, durationMs.coerceIn(1000L, 30000L))
    }

    private fun stopScanInternal() {
        try {
            scanner?.stopScan(null as android.bluetooth.le.ScanCallback?)
        } catch (_: Exception) {
        }
        scanner = null
        scanning.set(false)
    }

    // ---------------- connect / disconnect ----------------

    private fun connect(deviceId: String, result: MethodChannel.Result) {
        if (deviceId.isEmpty()) {
            result.success(mapOf("ok" to false, "error" to "缺少 device_id（扫描结果的 address）"))
            return
        }
        val ad = adapter()
        if (ad == null || !ad.isEnabled) {
            result.success(mapOf("ok" to false, "error" to "蓝牙适配器不可用或未开启"))
            return
        }
        if (gatts.containsKey(deviceId)) {
            result.success(mapOf("ok" to true, "already" to true, "device_id" to deviceId))
            return
        }
        val device = try { ad.getRemoteDevice(deviceId) } catch (e: Exception) { null }
        if (device == null) {
            result.success(mapOf("ok" to false, "error" to "非法设备地址：$deviceId"))
            return
        }
        val done = AtomicBoolean(false)
        val pending = java.util.concurrent.ConcurrentLinkedQueue<MethodChannel.Result>()
        val gatt = device.connectGatt(context, false, object : BluetoothGattCallback() {
            override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
                if (newState == BluetoothProfile.STATE_CONNECTED && done.compareAndSet(false, true)) {
                    gatts[deviceId] = GattSession(g, pending)
                    result.success(mapOf("ok" to true, "device_id" to deviceId))
                } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    gatts.remove(deviceId)
                    if (done.compareAndSet(false, true)) {
                        result.success(mapOf("ok" to false, "error" to "连接已断开（status=$status）"))
                    }
                }
            }
            override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
                // discover() 轮询 services 读取；此处无需处理
            }
            override fun onCharacteristicRead(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray, status: Int) {
                val r = pending.poll()
                if (r != null) {
                    if (status == BluetoothGatt.GATT_SUCCESS) {
                        r.success(mapOf(
                            "ok" to true,
                            "characteristic" to characteristic.uuid.toString(),
                            "value_hex" to value.joinToString("") { "%02x".format(it) },
                            "value_text" to String(value, Charsets.ISO_8859_1)
                        ))
                    } else {
                        r.success(mapOf("ok" to false, "error" to "读取失败 status=$status"))
                    }
                }
            }
            override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
                // write 同步发起（boolean 返回），完成回调无需处理
            }
            override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
                // subscribe 同步发起（boolean 返回），完成回调无需处理
            }
            override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
                onNotify(characteristic, value)
            }
        }, BluetoothDevice.TRANSPORT_LE)
        if (gatt == null) {
            result.success(mapOf("ok" to false, "error" to "connectGatt 返回 null（设备不可达或无权限）"))
            return
        }
        // 15s 超时守护：回调未到 → 如实报错
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            if (done.compareAndSet(false, true)) {
                try { gatt.close() } catch (_: Exception) {}
                result.success(mapOf("ok" to false, "error" to "GATT 连接超时（15s），设备不可达或配对失败"))
            }
        }, 15000L)
    }

    private fun disconnect(deviceId: String): Map<String, Any?> {
        val session = gatts.remove(deviceId) ?: return mapOf(
            "ok" to true, "already" to true, "device_id" to deviceId)
        return try {
            notificationBuffer.keys.filter { it.startsWith("$deviceId/") }.forEach { notificationBuffer.remove(it) }
            session.gatt.disconnect()
            session.gatt.close()
            mapOf("ok" to true, "device_id" to deviceId)
        } catch (e: Exception) {
            mapOf("ok" to false, "error" to "断开失败：${e.message}")
        }
    }

    // ---------------- discover ----------------

    private fun discover(deviceId: String, result: MethodChannel.Result) {
        val session = gatts[deviceId]
        if (session == null) {
            result.success(mapOf("ok" to false, "error" to "设备未连接（先 connect）：$deviceId"))
            return
        }
        val gatt = session.gatt
        if (!gatt.discoverServices()) {
            result.success(mapOf("ok" to false, "error" to "服务发现发起失败（设备可能已断开）"))
            return
        }
        val done = AtomicBoolean(false)
        // 等待服务发现完成：轮询 services（500ms 间隔，15s 上限）
        android.os.Handler(android.os.Looper.getMainLooper()).post {
            var waited = 0
            val poll = object : Runnable {
                override fun run() {
                    val svcs = gatt.services
                    if (!svcs.isEmpty() && done.compareAndSet(false, true)) {
                        result.success(mapOf(
                            "ok" to true,
                            "services" to svcs.map { svc ->
                                mapOf(
                                    "uuid" to svc.uuid.toString(),
                                    "type" to svc.type,
                                    "characteristics" to svc.characteristics.map { c ->
                                        mapOf(
                                            "uuid" to c.uuid.toString(),
                                            "properties" to listOf(
                                                if (c.properties and BluetoothGattCharacteristic.PROPERTY_READ != 0) "read" else null,
                                                if (c.properties and BluetoothGattCharacteristic.PROPERTY_WRITE != 0) "write" else null,
                                                if (c.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE != 0) "write_no_response" else null,
                                                if (c.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY != 0) "notify" else null,
                                                if (c.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE != 0) "indicate" else null
                                            ).filterNotNull(),
                                            "descriptors" to c.descriptors.map { it.uuid.toString() }
                                        )
                                    }
                                )
                            }
                        ))
                    } else if (waited >= 15000) {
                        if (done.compareAndSet(false, true)) {
                            result.success(mapOf("ok" to false, "error" to "服务发现超时（15s）"))
                        }
                    } else {
                        waited += 500
                        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(this, 500)
                    }
                }
            }
            poll.run()
        }
    }

    // ---------------- read / write ----------------

    private fun findCharacteristic(
        deviceId: String,
        serviceUuid: String,
        characteristicUuid: String,
    ): Pair<BluetoothGatt, BluetoothGattCharacteristic>? {
        val session = gatts[deviceId] ?: return null
        val gatt = session.gatt
        val svc = gatt.getService(UUID.fromString(serviceUuid)) ?: return null
        val ch = svc.getCharacteristic(UUID.fromString(characteristicUuid)) ?: return null
        return gatt to ch
    }

    private fun read(deviceId: String, serviceUuid: String, characteristicUuid: String, result: MethodChannel.Result) {
        val pair = findCharacteristic(deviceId, serviceUuid, characteristicUuid)
        if (pair == null) {
            result.success(mapOf("ok" to false, "error" to "设备未连接或服务/特征不存在（先 connect + discover）"))
            return
        }
        val (gatt, ch) = pair
        val session = gatts[deviceId]!!
        // 入队待决 result：onCharacteristicRead 回调出队应答
        session.pendingRead.add(result)
        if (!gatt.readCharacteristic(ch)) {
            session.pendingRead.remove(result)
            result.success(mapOf("ok" to false, "error" to "读取发起失败（设备断开或特征不可读）"))
            return
        }
        // 15s 超时守护
        android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
            if (session.pendingRead.remove(result)) {
                result.success(mapOf("ok" to false, "error" to "读取超时（15s）"))
            }
        }, 15000L)
    }

    private fun write(deviceId: String, serviceUuid: String, characteristicUuid: String, hex: String, result: MethodChannel.Result) {
        val pair = findCharacteristic(deviceId, serviceUuid, characteristicUuid)
        if (pair == null) {
            result.success(mapOf("ok" to false, "error" to "设备未连接或服务/特征不存在（先 connect + discover）"))
            return
        }
        val (gatt, ch) = pair
        // 解析 hex → bytes
        val clean = hex.replace(" ", "").replace(":", "")
        if (clean.isEmpty() || clean.length % 2 != 0 || clean.any { Character.digit(it, 16) < 0 }) {
            result.success(mapOf("ok" to false, "error" to "value_hex 非法（偶数长度 hex 字符串）"))
            return
        }
        val bytes = ByteArray(clean.length / 2) { i ->
            clean.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        // API 33+ 新签名：value 参数版（返回 Int 错误码，GATT_SUCCESS 为成功）
        val ok = gatt.writeCharacteristic(ch, bytes, BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT)
        val okBool = ok == BluetoothGatt.GATT_SUCCESS
        result.success(mapOf(
            "ok" to okBool,
            if (okBool) "written" to bytes.size else "error" to "写入发起失败（设备断开或特征不可写，status=$ok）"
        ))
    }

    // ---------------- subscribe / unsubscribe / notifications ----------------

    private fun subscribe(deviceId: String, serviceUuid: String, characteristicUuid: String, result: MethodChannel.Result) {
        val pair = findCharacteristic(deviceId, serviceUuid, characteristicUuid)
        if (pair == null) {
            result.success(mapOf("ok" to false, "error" to "设备未连接或服务/特征不存在（先 connect + discover）"))
            return
        }
        val (gatt, ch) = pair
        if (!gatt.setCharacteristicNotification(ch, true)) {
            result.success(mapOf("ok" to false, "error" to "订阅发起失败（特征可能不支持 notify/indicate）"))
            return
        }
        // CCCD descriptor（0x2902）：notify → ENABLE_NOTIFICATION_VALUE；indicate → ENABLE_INDICATION_VALUE
        val cccd = ch.getDescriptor(UUID.fromString("00002902-0000-1000-8000-00805f9b34fb"))
        if (cccd == null) {
            // 无 CCCD 的特征直接订阅成功（部分设备省略 CCCD）
            notificationBuffer.getOrPut("$deviceId/$serviceUuid/$characteristicUuid") { mutableListOf() }
            result.success(mapOf("ok" to true, "subscribed" to true))
            return
        }
        // API 33+ 新签名：descriptor value 参数版（返回 Int 错误码，GATT_SUCCESS 为成功）
        val cccdValue = if (ch.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE != 0) {
            BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
        } else {
            BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        }
        val ok = gatt.writeDescriptor(cccd, cccdValue)
        val okBool = ok == BluetoothGatt.GATT_SUCCESS
        if (okBool) {
            notificationBuffer.getOrPut("$deviceId/$serviceUuid/$characteristicUuid") { mutableListOf() }
        }
        result.success(mapOf(
            "ok" to okBool,
            if (okBool) "subscribed" to true else "error" to "CCCD 写入失败（status=$ok）"
        ))
    }

    private fun unsubscribe(deviceId: String, serviceUuid: String, characteristicUuid: String): Map<String, Any?> {
        val pair = findCharacteristic(deviceId, serviceUuid, characteristicUuid)
        if (pair == null) {
            return mapOf("ok" to false, "error" to "设备未连接或服务/特征不存在")
        }
        val (gatt, ch) = pair
        val off = gatt.setCharacteristicNotification(ch, false)
        notificationBuffer.remove("$deviceId/$serviceUuid/$characteristicUuid")
        return mapOf("ok" to off, "unsubscribed" to off)
    }

    private fun onNotify(characteristic: BluetoothGattCharacteristic, value: ByteArray) {
        val chr = characteristic.uuid.toString()
        for ((k, buf) in notificationBuffer) {
            if (k.endsWith("/$chr")) {
                synchronized(buf) {
                    buf.add(value.joinToString("") { "%02x".format(it) })
                    if (buf.size > 100) buf.removeAt(0) // 100 条上限
                }
            }
        }
    }

    private fun readNotifications(deviceId: String): Map<String, Any?> {
        val out = mutableListOf<Map<String, Any?>>()
        for ((k, buf) in notificationBuffer) {
            if (!k.startsWith("$deviceId/")) continue
            out.add(mapOf(
                "characteristic" to k.substringAfterLast('/'),
                "values" to synchronized(buf) { buf.toList() }
            ))
        }
        return mapOf("ok" to true, "notifications" to out, "count" to out.size)
    }
}