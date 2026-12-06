package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostSecureDeleteError
import github.realtvop.aonsoku.sdk.generated.HostSecureDeleteErrorException
import github.realtvop.aonsoku.sdk.generated.HostSecureDeletePayload
import github.realtvop.aonsoku.sdk.generated.HostSecureGetError
import github.realtvop.aonsoku.sdk.generated.HostSecureGetErrorException
import github.realtvop.aonsoku.sdk.generated.HostSecureGetPayload
import github.realtvop.aonsoku.sdk.generated.HostSecureSetError
import github.realtvop.aonsoku.sdk.generated.HostSecureSetErrorException
import github.realtvop.aonsoku.sdk.generated.HostSecureSetPayload
import java.security.KeyStore
import java.security.UnrecoverableKeyException
import javax.crypto.BadPaddingException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString

internal interface CoreSecureStorage {
    fun get(key: String): String?
    fun set(key: String, value: String)
    fun delete(key: String)
}

class UnreadableCoreSessionException : Exception()

internal class HostSecureStorageAdapter(private val backend: CoreSecureStorage) {
    private val lock = Any()

    fun drain() = synchronized(lock) { Unit }

    suspend fun readSessionRecord(key: String): String? = withContext(Dispatchers.IO) {
        synchronized(lock) { backend.get(key) }
    }

    suspend fun secureGet(payload: HostSecureGetPayload): String? = storageOperation(
        { backend.get(payload.key) },
        { HostSecureGetErrorException(HostSecureGetError.HostError(HostErrorKind.Other)) },
    )

    suspend fun secureSet(payload: HostSecureSetPayload) = storageOperation(
        { backend.set(payload.key, payload.value) },
        { HostSecureSetErrorException(HostSecureSetError.HostError(HostErrorKind.Other)) },
    )

    suspend fun secureDelete(payload: HostSecureDeletePayload) = storageOperation(
        { backend.delete(payload.key) },
        { HostSecureDeleteErrorException(HostSecureDeleteError.HostError(HostErrorKind.Other)) },
    )

    private suspend fun <T> storageOperation(operation: () -> T, failure: () -> Exception): T =
        withContext(Dispatchers.IO) {
            val context = currentCoroutineContext()
            try {
                synchronized(lock) {
                    context.ensureActive()
                    operation()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                throw failure()
            }
        }
}

internal class CoreKeystoreStorage(context: Context) : CoreSecureStorage {
    private val preferences = context.applicationContext.getSharedPreferences("aonsoku_unified_core", Context.MODE_PRIVATE)

    override fun get(key: String): String? = synchronized(lock) {
        val stored = preferences.all[key] ?: return@synchronized null
        try {
            decrypt(key, stored as? String ?: throw UnreadableCiphertext())
        } catch (_: UnreadableCiphertext) {
            if (key == CoreRuntimeBridge.SESSION_KEY) throw UnreadableCoreSessionException()
            delete(key)
            null
        }
    }

    private fun decrypt(key: String, stored: String): String {
        val parts = stored.split('.', limit = 2)
        if (parts.size != 2) throw UnreadableCiphertext()
        val iv = parts[0].decodeBase64()?.toByteArray() ?: throw UnreadableCiphertext()
        val ciphertext = parts[1].decodeBase64()?.toByteArray() ?: throw UnreadableCiphertext()
        if (iv.size != 12 || ciphertext.size < 16) throw UnreadableCiphertext()
        return try {
            val secret = keyStore().getKey(keyAlias, null) as? SecretKey ?: throw UnreadableCiphertext()
            val crypt = Cipher.getInstance(transformation)
            crypt.init(Cipher.DECRYPT_MODE, secret, GCMParameterSpec(128, iv))
            crypt.updateAAD(key.toByteArray(Charsets.UTF_8))
            crypt.doFinal(ciphertext).toString(Charsets.UTF_8)
        } catch (_: KeyPermanentlyInvalidatedException) {
            throw UnreadableCiphertext()
        } catch (error: UnrecoverableKeyException) {
            // A locked or temporarily unavailable keystore can also fail getKey.
            if (error.cause !is KeyPermanentlyInvalidatedException && keyStore().containsAlias(keyAlias)) throw error
            throw UnreadableCiphertext()
        } catch (_: BadPaddingException) {
            throw UnreadableCiphertext()
        }
    }

    override fun set(key: String, value: String): Unit = synchronized(lock) {
        val crypt = Cipher.getInstance(transformation)
        crypt.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        crypt.updateAAD(key.toByteArray(Charsets.UTF_8))
        val ciphertext = crypt.doFinal(value.toByteArray(Charsets.UTF_8)).toByteString().base64()
        val iv = crypt.iv.toByteString().base64()
        check(preferences.edit().putString(key, "$iv.$ciphertext").commit())
    }

    override fun delete(key: String): Unit = synchronized(lock) {
        check(preferences.edit().remove(key).commit())
    }

    fun reset() = synchronized(lock) {
        keyStore().deleteEntry(keyAlias)
        check(preferences.edit().clear().commit())
    }

    private fun keyStore() = KeyStore.getInstance(provider).apply { load(null) }

    private fun getOrCreateKey(): SecretKey {
        (keyStore().getKey(keyAlias, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, provider)
        val spec = KeyGenParameterSpec.Builder(
            keyAlias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private companion object {
        val lock = Any()
        const val provider = "AndroidKeyStore"
        const val keyAlias = "aonsoku_unified_core"
        const val transformation = "AES/GCM/NoPadding"
    }

    private class UnreadableCiphertext : Exception()
}
