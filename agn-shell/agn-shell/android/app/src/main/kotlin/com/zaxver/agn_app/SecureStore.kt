package com.zaxver.agn_app

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * v1.4.34 审计 I3（第十九批）：Keystore 加密存储。
 * AES-256-GCM：密钥常驻 AndroidKeyStore（不可导出），密文落
 * filesDir/secure_store/（IV 拼在密文前）。无 AndroidX security 依赖。
 */
object SecureStore {

    private const val KS_ALIAS = "agn_secure_store_v1"
    private const val DIR_NAME = "secure_store"

    private fun key(): SecretKey {
        val ks = java.security.KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(KS_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(KS_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    private fun dir(context: Context): File =
        File(context.filesDir, DIR_NAME).apply { mkdirs() }

    private fun fileFor(context: Context, key: String): File? {
        // 文件名 = key 的 hex（防路径穿越：拒绝 / .. 等）
        if (key.isBlank() || key.contains('/') || key.contains('\\') || key.contains("..")) return null
        val name = key.toByteArray().joinToString("") { "%02x".format(it) }
        return File(dir(context), name)
    }

    fun put(context: Context, key: String, value: String) {
        val f = fileFor(context, key) ?: throw IllegalArgumentException("invalid key: $key")
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val iv = cipher.iv // GCM 12 字节
        val ct = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        f.writeBytes(iv + ct)
    }

    fun get(context: Context, key: String): String? {
        val f = fileFor(context, key) ?: return null
        if (!f.exists()) return null
        val raw = f.readBytes()
        if (raw.size < 13) return null // 12 IV + 至少 1 字节密文
        val iv = raw.copyOfRange(0, 12)
        val ct = raw.copyOfRange(12, raw.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
        return String(cipher.doFinal(ct), Charsets.UTF_8)
    }

    fun delete(context: Context, key: String): Boolean {
        val f = fileFor(context, key) ?: return false
        return f.exists() && f.delete()
    }
}