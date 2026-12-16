package github.realtvop.aonsoku.session

import github.realtvop.aonsoku.plugins.bridge.AuthenticationService
import github.realtvop.aonsoku.plugins.bridge.ServerCredentials
import github.realtvop.aonsoku.plugins.bridge.SubsonicAuthBuilder
import github.realtvop.aonsoku.plugins.core.CoreRuntimeBridge
import github.realtvop.aonsoku.plugins.core.UnreadableCoreSessionException
import github.realtvop.aonsoku.plugins.audio.AudioCacheService
import github.realtvop.aonsoku.plugins.preferences.PreferencesService
import github.realtvop.aonsoku.sdk.generated.AccountScope
import github.realtvop.aonsoku.sdk.generated.SessionAccount
import github.realtvop.aonsoku.sdk.generated.SessionAccountAuthType
import github.realtvop.aonsoku.sdk.generated.SessionCanKeepServerDataPayload
import github.realtvop.aonsoku.sdk.generated.SessionChangeServerPayload
import github.realtvop.aonsoku.sdk.generated.SessionResolveAccountSwitchPayload
import github.realtvop.aonsoku.sdk.generated.SessionResolveAccountSwitchPayloadDecision
import github.realtvop.aonsoku.sdk.generated.SessionUpdateFallbackUrlPayload
import github.realtvop.aonsoku.sdk.generated.SignInInput
import github.realtvop.aonsoku.sdk.generated.PendingAccountSwitch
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
import kotlinx.coroutines.flow.first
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
    private val resetUnreadableCoreData: suspend () -> Unit,
    private val audioCache: AudioCacheService,
    private val clearAccountData: suspend () -> Unit,
    private val stopAccountServices: suspend () -> Unit,
) {
    private val _state = MutableStateFlow<SessionState>(SessionState.SignedOut)
    private val transitions = Mutex()
    private var watcher: Job? = null
    @Volatile private var admission = 0L
    @Volatile internal var admittedBridge: CoreRuntimeBridge? = null
        private set

    /**
     * Set while [state] shows the account the native mirror remembers and
     * the core has not admitted it yet, so the first frame need not wait for
     * the core to start.
     */
    private val provisional = MutableStateFlow(false)

    val state: StateFlow<SessionState> = _state.asStateFlow()

    val credentials: ServerCredentials?
        get() = if (admittedBridge == null) null else (_state.value as? SessionState.SignedIn)?.credentials

    internal fun accountRevision(): Long? = admission.takeIf { credentials != null }

    /**
     * Shows the account of the native credential mirror before the core
     * starts. [restore] then admits it, or signs out when the core has no
     * such account. Nothing is shown while a sign-out or an unreadable core
     * session is still to be finished.
     */
    suspend fun restoreLocal() {
        val stored = preferences.getAllPreferences()
        if (stored[signOutKey] != null || stored[unreadableSessionKey] != null) return
        val credentials = withContext(Dispatchers.IO) { authentication.getCredentials() } ?: return
        if (_state.value != SessionState.SignedOut || admittedBridge != null) return
        provisional.value = true
        _state.value = SessionState.SignedIn(credentials)
    }

    /** Waits while the account shown by [restoreLocal] is not admitted or refused yet. */
    internal suspend fun awaitAdmission() {
        provisional.first { !it }
    }

    suspend fun restore() = try {
        transitions.withLock {
            val runtime = preparedBridge()
            val restored = finishPendingSignOut(runtime) ?: runtime.client.session.getState()
            applyTransition(runtime, restored)
        }
    } finally {
        // A core that failed to restore shows sign-in, as before the mirror.
        if (provisional.value && admittedBridge == null) _state.value = SessionState.SignedOut
        endProvisional()
    }

    /** Lets the calls waiting in [awaitAdmission] go on: admitted, or refused. */
    private fun endProvisional() {
        provisional.value = false
    }

    // Account services may call into the account while they stop; they must
    // not wait for an admission that this transition is ending.
    private suspend fun stopServices() {
        endProvisional()
        stopAccountServices()
    }

    private suspend fun clearData() {
        endProvisional()
        clearAccountData()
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
                closeAdmission()
                _state.value = SessionState.SignedOut
                withContext(NonCancellable) {
                    if (before != null) stopServices()
                    // signIn can immediately admit an account. Its transport
                    // must never be one handed out to a previous account.
                    shutdownBridge()
                    runtime = bridge()
                    try {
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
        val runtime = checkNotNull(admittedBridge)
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
        val runtime = admittedBridge ?: return true
        return attempt(false) {
            runtime.client.subsonic.ping()
            true
        }
    }

    suspend fun canKeepServerData(primaryUrl: String): Boolean {
        val primary = canonicalUrl(primaryUrl) ?: return false
        val runtime = admittedBridge ?: return false
        return attempt(false) {
            runtime.client.session.canKeepServerData(SessionCanKeepServerDataPayload(primary)) &&
                admittedBridge === runtime
        }
    }

    suspend fun saveServerUrls(primaryUrl: String, fallbackUrl: String, keepLocalData: Boolean = false): Boolean {
        val primary = canonicalUrl(primaryUrl) ?: return false
        val fallback = if (fallbackUrl.isBlank()) null else canonicalUrl(fallbackUrl) ?: return false
        return transitions.withLock {
            val current = credentials ?: return false
            val runtime = checkNotNull(admittedBridge)
            withContext(NonCancellable) {
                attempt(false) {
                    val existing = canonicalUrl(settings.current.server.primaryUrl.ifEmpty { current.serverUrl })
                    if (primary == existing) {
                        val next = runtime.client.session.updateFallbackUrl(SessionUpdateFallbackUrlPayload(fallback))
                        // Keep the watcher and every account-scoped RPC on the existing runtime.
                        mirror(runtime, (next as CoreSessionState.SignedIn).session)
                    } else {
                        closeAdmission()
                        val next = try {
                            runtime.client.session.changeServer(SessionChangeServerPayload(fallback, primary, keepLocalData))
                        } catch (error: Exception) {
                            // A failed probe leaves the old account and its services in place.
                            val existing = runtime.client.session.getState()
                            if (existing is CoreSessionState.SignedIn) applyTransition(runtime, existing)
                            throw error
                        }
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
        if (preferences.getAllPreferences()[unreadableSessionKey] != null) return recoverUnreadableSession()
        val runtime = bridge()
        try {
            if (runtime.readSessionRecord() != null) return runtime
        } catch (_: UnreadableCoreSessionException) {
            preferences.setPreference(unreadableSessionKey, "1")
            return recoverUnreadableSession()
        }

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

    private suspend fun recoverUnreadableSession() = withContext(NonCancellable) {
        closeAdmission()
        _state.value = SessionState.SignedOut
        stopServices()
        shutdownBridge()
        clearData()
        clearNativeSession()
        resetUnreadableCoreData()
        preferences.deletePreference(unreadableSessionKey)
        bridge()
    }

    private suspend fun finishPendingSignOut(runtime: CoreRuntimeBridge): CoreSessionState? {
        if (preferences.getAllPreferences()[signOutKey] == null) return null
        closeAdmission()
        _state.value = SessionState.SignedOut
        try {
            stopServices()
            if (runtime.client.session.getState() is CoreSessionState.SignedIn) {
                runtime.client.playback.clear()
            }
            runtime.client.session.eraseAccount()
            shutdownBridge()
            clearData()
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
        closeAdmission()
        if (state is CoreSessionState.SignedOut) {
            clearNativeSession()
            return
        }
        var activeRuntime = runtime
        if (state is CoreSessionState.PendingSwitch) {
            try {
                withContext(NonCancellable) {
                    stopServices()
                    // Drain the old transport while the persisted state still
                    // has no admitted account. Resolve only on its replacement.
                    shutdownBridge()
                    val decision = if (keepLocalData) {
                        SessionResolveAccountSwitchPayloadDecision.Keep
                    } else {
                        clearData()
                        SessionResolveAccountSwitchPayloadDecision.Erase
                    }
                    activeRuntime = bridge()
                    val resolved = activeRuntime.client.session.resolveAccountSwitch(SessionResolveAccountSwitchPayload(decision))
                    val account = (resolved as CoreSessionState.SignedIn).session
                    mirror(activeRuntime, account, state.pendingAccountSwitch.takeIf { keepLocalData })
                }
            } catch (error: Exception) {
                clearNativeSession()
                throw error
            }
        } else {
            mirror(activeRuntime, (state as CoreSessionState.SignedIn).session)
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

    private fun closeAdmission() {
        admittedBridge = null
        audioCache.closeLegacyAdmission()
        admission++
        watcher?.cancel()
        watcher = null
    }

    private suspend fun mirror(runtime: CoreRuntimeBridge, account: SessionAccount, kept: PendingAccountSwitch? = null) {
        val record = runtime.readSessionRecord()?.let { json.decodeFromString(StoredSession.serializer(), it) }
        val stored = checkNotNull(record?.credentials)
        check(stored.account == account.account)
        audioCache.admitLegacyOwner(ownerKey(stored.account), previousOwner = kept?.previousOwner?.let(::ownerKey))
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
        admittedBridge = runtime
        _state.value = SessionState.SignedIn(next)
        endProvisional()
    }

    private fun ownerKey(account: AccountScope) =
        "${account.primaryServerUrl.length}:${account.primaryServerUrl}${account.username}"

    private suspend fun clearNativeSession() {
        withContext(Dispatchers.IO) { authentication.clearCredentials() }
        settings.updateAndPersist { it.copy(server = ServerUrlSettings()) }
        _state.value = SessionState.SignedOut
        endProvisional()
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
        private const val unreadableSessionKey = "session.core-unreadable.v1"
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
