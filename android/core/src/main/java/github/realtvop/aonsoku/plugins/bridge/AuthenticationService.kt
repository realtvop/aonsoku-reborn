package github.realtvop.aonsoku.plugins.bridge

import android.content.Context

/**
 * Application-scoped holder of the encrypted signing credentials. The core's
 * Session domain signs in and talks to the server; this keeps only the
 * mirror the host needs to sign stream, cover art and avatar URLs, which
 * must never cross the core contract.
 */
class AuthenticationService private constructor(context: Context) {
    private val appContext = context.applicationContext
    private val credentialStore = AndroidCredentialStore(appContext)

    fun getCredentials(): ServerCredentials? = credentialStore.retrieve()

    fun hasCredentials(): Boolean = credentialStore.exists()

    fun storeCredentials(credentials: ServerCredentials) = credentialStore.store(credentials)

    fun clearCredentials() = credentialStore.delete()

    companion object {
        @Volatile
        private var instance: AuthenticationService? = null

        fun getInstance(context: Context): AuthenticationService = instance ?: synchronized(this) {
            instance ?: AuthenticationService(context.applicationContext).also { instance = it }
        }
    }
}
