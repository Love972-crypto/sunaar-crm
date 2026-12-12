package com.anvatrix.anvatrix_crm

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Stable AAD derives only from persisted identity columns, never row order or process state. */
internal object MovementQueueAad {
    fun config(sessionId: String, field: String): String = "movement:$sessionId:config:$field"

    fun point(sessionId: String, devicePointId: Long): String =
        "movement:$sessionId:point:$devicePointId"
}

/** Android-Keystore AES-GCM envelope for movement credentials and queued point payloads. */
internal object MovementQueueCrypto {
    private const val KEYSTORE = "AndroidKeyStore"
    private const val ALIAS = "anvatrix_movement_queue_aes_v2"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val VERSION: Byte = 1
    private const val TAG_BITS = 128

    private val keyLock = Any()

    fun encrypt(plainText: String, aad: String): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        cipher.updateAAD(aad.toByteArray(Charsets.UTF_8))
        val iv = cipher.iv
        require(iv.isNotEmpty() && iv.size <= 255)
        val encrypted = cipher.doFinal(plainText.toByteArray(Charsets.UTF_8))
        return ByteArray(2 + iv.size + encrypted.size).also { out ->
            out[0] = VERSION
            out[1] = iv.size.toByte()
            System.arraycopy(iv, 0, out, 2, iv.size)
            System.arraycopy(encrypted, 0, out, 2 + iv.size, encrypted.size)
        }
    }

    fun decrypt(envelope: ByteArray, aad: String): String {
        require(envelope.size >= 3 && envelope[0] == VERSION) { "invalid movement envelope" }
        val ivLength = envelope[1].toInt() and 0xff
        require(ivLength > 0 && envelope.size > 2 + ivLength) { "invalid movement IV" }
        val iv = envelope.copyOfRange(2, 2 + ivLength)
        val encrypted = envelope.copyOfRange(2 + ivLength, envelope.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(TAG_BITS, iv))
        cipher.updateAAD(aad.toByteArray(Charsets.UTF_8))
        return cipher.doFinal(encrypted).toString(Charsets.UTF_8)
    }

    private fun secretKey(): SecretKey = synchronized(keyLock) {
        val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey) ?: KeyGenerator
            .getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
            .apply {
                init(
                    KeyGenParameterSpec.Builder(
                        ALIAS,
                        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                    )
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setRandomizedEncryptionRequired(true)
                        .build(),
                )
            }
            .generateKey()
    }
}
