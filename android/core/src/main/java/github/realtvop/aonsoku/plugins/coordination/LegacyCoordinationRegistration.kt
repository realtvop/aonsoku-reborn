package github.realtvop.aonsoku.plugins.coordination

import android.content.Context
import android.util.Base64
import android.util.Log
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import org.json.JSONObject

/// The registration the pre-core coordination runtime saved: tokens wrapped
/// with AES-GCM by a Keystore-backed key in SharedPreferences, and the
/// non-secret server and identity URLs beside them. The core owns
/// registrations now; this only reads the saved one for the one-time import
/// and erases it afterwards. Nothing writes it any more.
data class CoordinationTokenBundle(
    val accessToken: String,
    val refreshToken: String,
    val accessTokenExpiresAt: Long,
    val deviceId: String,
    val accountId: String,
    val historyLimit: Int,
)

internal class CoordinationTokenStore(context: Context) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun retrieve(): CoordinationTokenBundle? {
        val raw = prefs.getString(KEY_TOKENS, null) ?: return null
        return try {
            val box = JSONObject(raw)
            val iv = Base64.decode(box.getString("iv"), Base64.NO_WRAP)
            val encrypted = Base64.decode(box.getString("data"), Base64.NO_WRAP)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(
                Cipher.DECRYPT_MODE,
                existingKey() ?: return null,
                GCMParameterSpec(GCM_TAG_LENGTH_BITS, iv),
            )
            val decrypted = cipher.doFinal(encrypted).toString(Charsets.UTF_8)
            val payload = JSONObject(decrypted)
            CoordinationTokenBundle(
                accessToken = payload.getString("accessToken"),
                refreshToken = payload.getString("refreshToken"),
                accessTokenExpiresAt = payload.optLong("accessTokenExpiresAt", 0L),
                deviceId = payload.getString("deviceId"),
                accountId = payload.getString("accountId"),
                historyLimit = payload.optInt("historyLimit", 100),
            )
        } catch (e: Exception) {
            Log.e(TAG, "Failed to decrypt coordination tokens", e)
            null
        }
    }

    fun delete() {
        prefs.edit().remove(KEY_TOKENS).apply()
    }

    private fun existingKey(): SecretKey? {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        return keyStore.getKey(KEY_ALIAS, null) as? SecretKey
    }

    companion object {
        private const val TAG = "CoordTokenStore"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "aonsoku_coordination_tokens"
        internal const val PREFS_NAME = "aonsoku_coordination"
        private const val KEY_TOKENS = "tokens_encrypted"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_LENGTH_BITS = 128
    }
}

/** Saved legacy registration: server URL, identity URL and tokens. */
class LegacyCoordinationRegistration(context: Context) {
    private val appContext = context.applicationContext
    private val tokenStore = CoordinationTokenStore(appContext)

    /** The stored (serverUrl, identityUrl) pair, if both are present. */
    fun loadConfig(): Pair<String, String>? {
        val prefs = appContext.getSharedPreferences(CoordinationTokenStore.PREFS_NAME, 0)
        val serverUrl = prefs.getString(KEY_SERVER_URL, null) ?: return null
        val identityUrl = prefs.getString(KEY_IDENTITY_URL, null) ?: return null
        return serverUrl to identityUrl
    }

    fun loadTokens(): CoordinationTokenBundle? = tokenStore.retrieve()

    /** Erases the tokens and the URLs; the Keystore key stays unused. */
    fun clear() {
        tokenStore.delete()
        appContext.getSharedPreferences(CoordinationTokenStore.PREFS_NAME, 0).edit()
            .remove(KEY_SERVER_URL)
            .remove(KEY_IDENTITY_URL)
            .apply()
    }

    private companion object {
        const val KEY_SERVER_URL = "server_url"
        const val KEY_IDENTITY_URL = "identity_url"
    }
}
