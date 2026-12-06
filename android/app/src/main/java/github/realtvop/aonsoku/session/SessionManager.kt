package github.realtvop.aonsoku.session

import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.bridge.ServerCredentials
import github.realtvop.aonsoku.plugins.bridge.SubsonicAuthBuilder
import github.realtvop.aonsoku.plugins.core.CoreRuntimeBridge
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.sdk.generated.AccountScope
import github.realtvop.aonsoku.sdk.generated.SessionAccount
import github.realtvop.aonsoku.sdk.generated.SessionAccountAuthType
import github.realtvop.aonsoku.sdk.generated.SessionChangeServerPayload
import github.realtvop.aonsoku.sdk.generated.SessionResolveAccountSwitchPayload
import github.realtvop.aonsoku.sdk.generated.SessionResolveAccountSwitchPayloadDecision
import github.realtvop.aonsoku.sdk.generated.SessionUpdateFallbackUrlPayload
import github.realtvop.aonsoku.sdk.generated.SignInInput
import github.realtvop.aonsoku.sdk.generated.SubsonicProbeServerPayload
import github.realtvop.aonsoku.sdk.generated.SubsonicServerInfo
import github.realtvop.aonsoku.sdk.generated.SessionState as CoreSessionState
import github.realtvop.aonsoku.settings.ServerUrlSettings
import github.realtvop.aonsoku.settings.SettingsRepository
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.EncodeDefault
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.net.URI
import java.util.Locale

sealed interface SessionState {
    data object SignedOut : SessionState

    data class SignedIn(val credentials: ServerCredentials) : SessionState
}

sealed interface LoginResult {
    data object Success : LoginResult

    /** The server speaks a Subsonic protocol older than 1.15.0. */
    data object IncompatibleServer : LoginResult

    data object Failed : LoginResult
}

/**
 * Serializes account transitions and mirrors admitted credentials for the
 * native playback, downloads and coordination services.
 */
class SessionManager(
    private val authentication: AuthenticationService,
    private val preferences: PreferencesService,
    private val settings: SettingsRepository,
    private val scope: CoroutineScope,
    private val bridge: suspend () -> CoreRuntimeBridge,
    private val stageLegacyLibrary: suspend (CoreRuntimeBridge) -> Unit,
    private val hasLegacyLibrary: suspend () -> Boolean,
    private val shutdownBridge: suspend () -> Unit,
    private val clearAccountData: suspend (switching: Boolean) -> Unit,
    private val stopAccountServices: suspend () -> Unit,
) {
    private val _state = MutableStateFlow<SessionState>(SessionState.SignedOut)
    private val transitions = Mutex()
    private var watcher: Job? = null
    @Volatile private var admission = 0L
    @Volatile private var switchingAccount = false

    val state: StateFlow<SessionState> = _state.asStateFlow()

    val credentials: ServerCredentials?
        get() = if (switchingAccount) null else (_state.value as? SessionState.SignedIn)?.credentials

    internal fun accountRevision(): Long? = admission.takeIf { credentials != null }

    suspend fun restore() = transitions.withLock {
        val runtime = preparedBridge()
        val restored = finishPendingSignOut(runtime) ?: runtime.client.session.getState()
        applyTransition(runtime, restored)
    }

    suspend fun login(
        url: String,
        username: String,
        password: String,
        allowIncompatible: Boolean = false,
    ): LoginResult {
        val primary = canonicalUrl(url) ?: return LoginResult.Failed
        return transitions.withLock {
            attempt(LoginResult.Failed) {
                var runtime = preparedBridge()
                if (finishPendingSignOut(runtime) != null) runtime = bridge()
                if (!allowIncompatible) {
                    val info = attempt<SubsonicServerInfo?>(null) {
                        runtime.client.subsonic.probeServer(SubsonicProbeServerPayload(primary))
                    }
                    if (info != null && SubsonicAuthBuilder.parseVersionNumber(info.protocolVersion) < MIN_PROTOCOL_VERSION) {
                        return@attempt LoginResult.IncompatibleServer
                    }
                }
                val before = credentials
                stopObserving()
                _state.value = SessionState.SignedOut
                withContext(NonCancellable) {
                    try {
                        if (before != null) stopAccountServices()
                        val next = runtime.client.session.signIn(
                            SignInInput(password = password, primaryServerUrl = primary, username = username),
                        )
                        applyTransition(runtime, next)
                        LoginResult.Success
                    } finally {
                        // A failed authentication may already have closed the old scope.
                        if (credentials == null && before != null &&
                            runtime.client.session.getState() is CoreSessionState.SignedOut
                        ) {
                            clearNativeSession()
                        }
                    }
                }
            }
        }
    }

    /** Selects the primary when reachable, otherwise the configured fallback. */
    suspend fun selectConfiguredServer(): Boolean = transitions.withLock {
        val current = credentials ?: return false
        val runtime = bridge()
        val fallback = current.fallbackUrl
        attempt(false) {
            val result = runtime.client.session.updateFallbackUrl(SessionUpdateFallbackUrlPayload(fallback))
            mirror(runtime, (result as CoreSessionState.SignedIn).session)
            true
        }.also { reachable ->
            if (!reachable) settings.update { it.copy(server = it.server.copy(activeServerType = null)) }
        }
    }

    suspend fun isServerReachable(): Boolean {
        if (credentials == null) return true
        return attempt(false) {
            bridge().client.subsonic.ping()
            true
        }
    }

    suspend fun saveServerUrls(primaryUrl: String, fallbackUrl: String, keepLocalData: Boolean = false): Boolean {
        val primary = canonicalUrl(primaryUrl) ?: return false
        val fallback = if (fallbackUrl.isBlank()) null else canonicalUrl(fallbackUrl) ?: return false
        return transitions.withLock {
            val current = credentials ?: return false
            val runtime = bridge()
            withContext(NonCancellable) {
                attempt(false) {
                    val existing = canonicalUrl(settings.current.server.primaryUrl.ifEmpty { current.serverUrl })
                    if (primary == existing) {
                        val next = runtime.client.session.updateFallbackUrl(SessionUpdateFallbackUrlPayload(fallback))
                        // Keep the watcher and every account-scoped RPC on the existing runtime.
                        mirror(runtime, (next as CoreSessionState.SignedIn).session)
                    } else {
                        val next = runtime.client.session.changeServer(SessionChangeServerPayload(fallback, primary))
                        applyTransition(runtime, next, keepLocalData)
                    }
                    true
                }
            }
        }
    }

    suspend fun logout() = transitions.withLock {
        // Persist intent before closing either session. A process death or a
        // failed erase retries on launch and before any subsequent login.
        withContext(NonCancellable) {
            preferences.setPreference(signOutKey, "1")
            finishPendingSignOut(preparedBridge())
        }
        Unit
    }

    private suspend fun preparedBridge(): CoreRuntimeBridge {
        val runtime = bridge()
        if (runtime.readSessionRecord() != null) return runtime

        val stored = withContext(Dispatchers.IO) { authentication.getCredentials() }
        val active = stored?.serverUrl?.let(::canonicalUrl)
        val server = settings.current.server
        val record = if (stored != null && active != null) {
            val primary = canonicalUrl(server.primaryUrl) ?: active
            val fallback = canonicalUrl(server.fallbackUrl.ifBlank { stored.fallbackUrl.orEmpty() })
                ?.takeUnless { it == primary }
            // A fallback selected by the native runtime is part of this same account.
            val account = AccountScope(primary, stored.username)
            val auth = if (stored.authType == "token") SessionAccountAuthType.Token else SessionAccountAuthType.Password
            stageLegacyLibrary(runtime)
            StoredSession(
                tag = "signedIn",
                credentials = StoredCredentials(
                    account, fallback, active.takeIf { it == primary || it == fallback } ?: primary,
                    auth, stored.password, SubsonicServerInfo(false, stored.protocolVersion, stored.serverType),
                ),
            )
        } else {
            val owner = if (hasLegacyLibrary()) AccountScope("", "") else null
            StoredSession(tag = "signedOut", owner = owner)
        }
        runtime.seedSessionRecord(json.encodeToString(StoredSession.serializer(), record))
        return runtime
    }

    private suspend fun finishPendingSignOut(runtime: CoreRuntimeBridge): CoreSessionState? {
        if (preferences.getAllPreferences()[signOutKey] == null) return null
        stopObserving()
        _state.value = SessionState.SignedOut
        try {
            stopAccountServices()
            if (runtime.client.session.getState() is CoreSessionState.SignedIn) {
                runtime.client.playback.clear()
            }
            runtime.client.session.eraseAccount()
            clearAccountData(false)
            clearNativeSession()
            preferences.deletePreference(signOutKey)
        } finally {
            shutdownBridge()
        }
        return CoreSessionState.SignedOut
    }

    private suspend fun applyTransition(
        runtime: CoreRuntimeBridge,
        state: CoreSessionState,
        keepLocalData: Boolean = false,
    ) {
        stopObserving()
        if (state is CoreSessionState.SignedOut) {
            clearNativeSession()
            return
        }
        var admitted = state
        var activeRuntime = runtime
        if (state is CoreSessionState.PendingSwitch) {
            switchingAccount = true
            try {
                withContext(NonCancellable) {
                    val decision = if (keepLocalData) {
                        stopAccountServices()
                        SessionResolveAccountSwitchPayloadDecision.Keep
                    } else {
                        clearAccountData(true)
                        SessionResolveAccountSwitchPayloadDecision.Erase
                    }
                    admitted = runtime.client.session.resolveAccountSwitch(SessionResolveAccountSwitchPayload(decision))
                    // Callers holding an earlier client cannot address the new account.
                    shutdownBridge()
                    activeRuntime = bridge()
                    mirror(activeRuntime, (admitted as CoreSessionState.SignedIn).session)
                }
            } catch (error: Exception) {
                clearNativeSession()
                throw error
            } finally {
                switchingAccount = false
            }
        } else {
            mirror(activeRuntime, (admitted as CoreSessionState.SignedIn).session)
        }
        val revision = admission
        watcher = scope.launch {
            attempt(Unit) {
                activeRuntime.client.session.watchState().collect { update ->
                    if (update is CoreSessionState.SignedIn) {
                        transitions.withLock {
                            if (admission == revision) {
                                val stateNow = activeRuntime.client.session.getState()
                                if (stateNow is CoreSessionState.SignedIn) mirror(activeRuntime, stateNow.session)
                            }
                        }
                    }
                }
            }
        }
    }

    private fun stopObserving() {
        admission++
        watcher?.cancel()
        watcher = null
    }

    private suspend fun mirror(runtime: CoreRuntimeBridge, account: SessionAccount) {
        val record = runtime.readSessionRecord()?.let { json.decodeFromString(StoredSession.serializer(), it) }
        val stored = checkNotNull(record?.credentials)
        check(stored.account == account.account)
        val next = ServerCredentials(
            stored.activeUrl, stored.account.username, stored.secret,
            if (stored.authType == SessionAccountAuthType.Token) "token" else "password",
            stored.server.protocolVersion, stored.server.serverType, stored.fallbackUrl,
        )
        withContext(Dispatchers.IO) {
            if (authentication.getCredentials() != next) authentication.storeCredentials(next)
        }
        val server = ServerUrlSettings(
            stored.account.primaryServerUrl,
            stored.fallbackUrl.orEmpty(),
            if (stored.activeUrl == stored.account.primaryServerUrl) "primary" else "fallback",
        )
        if (server != settings.current.server) settings.update { it.copy(server = server) }
        _state.value = SessionState.SignedIn(next)
    }

    private suspend fun clearNativeSession() {
        withContext(Dispatchers.IO) { authentication.clearCredentials() }
        settings.updateAndPersist { it.copy(server = ServerUrlSettings()) }
        _state.value = SessionState.SignedOut
    }

    private suspend fun <T> attempt(fallback: T, block: suspend () -> T): T = try {
        block()
    } catch (error: CancellationException) {
        throw error
    } catch (error: Exception) {
        android.util.Log.w("SessionManager", "Core session operation failed (${error.javaClass.simpleName})")
        fallback
    }

    @OptIn(ExperimentalSerializationApi::class)
    @Serializable
    private data class StoredSession(
        @SerialName("_tag") val tag: String,
        @EncodeDefault val owner: AccountScope? = null,
        val credentials: StoredCredentials? = null,
    )

    @Serializable
    private data class StoredCredentials(
        val account: AccountScope,
        val fallbackUrl: String?,
        val activeUrl: String,
        val authType: SessionAccountAuthType,
        val secret: String,
        val server: SubsonicServerInfo,
    )

    companion object {
        private const val signOutKey = "session.core-sign-out.v1"
        private val json = Json { ignoreUnknownKeys = true }

        internal fun canonicalUrl(url: String): String? {
            val address = normalizeServerUrl(url).substringBefore('#').substringBefore('?')
            val uri = runCatching { URI(address) }.getOrNull() ?: return null
            val scheme = uri.scheme?.lowercase(Locale.ROOT)
            val host = uri.host?.lowercase(Locale.ROOT) ?: return null
            if (scheme != "http" && scheme != "https" || uri.rawUserInfo != null) return null
            val port = uri.port
            if (port == 0 || port > 65535) return null
            val defaultPort = if (scheme == "http") 80 else 443
            val suffix = if (port < 0 || port == defaultPort) "" else ":$port"
            return "$scheme://$host$suffix${uri.rawPath.orEmpty().trimEnd('/')}"
        }

        /** Subsonic 1.15.0, encoded like [SubsonicAuthBuilder.parseVersionNumber]. */
        private const val MIN_PROTOCOL_VERSION = 11500

        fun normalizeServerUrl(url: String): String = url.trim().trimEnd('/')

        fun isValidServerUrl(url: String): Boolean = runCatching {
            val uri = URI(url)
            (uri.scheme == "http" || uri.scheme == "https") && !uri.host.isNullOrEmpty()
        }.getOrDefault(false)
    }
}
