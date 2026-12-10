package com.carriez.flutter_hbb

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object TailnetKey {
    fun load(context: Context): String {
        val alias = "t-rustdesk-tailnet"
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val key = store.getKey(alias, null) as? SecretKey ?: KeyGenerator
            .getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
                generateKey()
            }
        val file = AtomicFile(File(context.noBackupFilesDir, "tailnet-key"))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        val bytes = if (file.baseFile.exists()) {
            val saved = file.readFully()
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, saved.copyOfRange(0, 12)))
            cipher.doFinal(saved.copyOfRange(12, saved.size))
        } else {
            val raw = ByteArray(32).also { SecureRandom().nextBytes(it) }
            cipher.init(Cipher.ENCRYPT_MODE, key)
            val wrapped = cipher.iv + cipher.doFinal(raw)
            val out = file.startWrite()
            try { out.write(wrapped); file.finishWrite(out) }
            catch (e: Exception) { file.failWrite(out); throw e }
            raw
        }
        return Base64.encodeToString(bytes, Base64.NO_WRAP)
    }
}
