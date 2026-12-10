package github.realtvop.aonsoku.data.companion

import github.realtvop.aonsoku.data.api.ApiException
import github.realtvop.aonsoku.data.parseIsoTimestamp
import github.realtvop.aonsoku.i18n.Translations
import github.realtvop.aonsoku.sdk.generated.CompanionCapabilitiesError
import github.realtvop.aonsoku.sdk.generated.CompanionCapabilitiesErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionClearConnectionError
import github.realtvop.aonsoku.sdk.generated.CompanionClearConnectionErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionConnectionError
import github.realtvop.aonsoku.sdk.generated.CompanionConnectionErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionExploreError
import github.realtvop.aonsoku.sdk.generated.CompanionExploreErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionFeedError
import github.realtvop.aonsoku.sdk.generated.CompanionFeedErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionItemError
import github.realtvop.aonsoku.sdk.generated.CompanionItemErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionSearchError
import github.realtvop.aonsoku.sdk.generated.CompanionSearchErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionSetConnectionError
import github.realtvop.aonsoku.sdk.generated.CompanionSetConnectionErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionStationNextError
import github.realtvop.aonsoku.sdk.generated.CompanionStationNextErrorException
import github.realtvop.aonsoku.sdk.generated.CompanionStationsError
import github.realtvop.aonsoku.sdk.generated.CompanionStationsErrorException
import org.json.JSONObject
import java.text.DateFormat
import java.util.Date
import java.util.Locale

/**
 * A failed Companion call, read from whichever `Companion*ErrorException`
 * the core returned (they all carry the same `CompanionError`), or made up
 * for a failure that never reached the server. Mirrors the iOS
 * `CompanionFailure`.
 */
class CompanionFailure(
    /** The server's code (`NOT_FOUND`, `PLUGIN_BUSY`…) or a client one (`NETWORK`, `TIMEOUT`, `CLIENT`…). */
    val code: String,
    /** The server's own message, in English. */
    override val message: String,
    /** The HTTP status; 0 when no answer arrived. */
    val status: Int = 0,
    /** The server's `details`, as JSON. */
    val detailsJson: String? = null,
) : Exception(message) {
    /** The server rejected this device's token. */
    val isUnauthorized: Boolean get() = status == 401 || code == "UNAUTHORIZED"

    /** No answer: the server could not be reached. */
    val isUnreachable: Boolean get() = code == "NETWORK"

    /** The page or provider is not there (any more). */
    val isNotFound: Boolean get() = status == 404 || code == "NOT_FOUND"

    private val details: JSONObject? by lazy {
        detailsJson?.let { runCatching { JSONObject(it) }.getOrNull() }
    }

    /**
     * A message a person can act on: translated for the codes they can do
     * something about, otherwise the server's own.
     */
    fun message(strings: Translations): String {
        if (status == 401) return strings.t("companion.unauthorized")
        KEYS[code]?.let { return strings.t(it) }
        return when (code) {
            "RATE_LIMITED" -> {
                val reset = details?.optString("resetAt")?.let(::parseIsoTimestamp)
                if (reset != null) {
                    val time = DateFormat.getTimeInstance(DateFormat.SHORT, Locale.getDefault()).format(Date(reset))
                    strings.t("companion.error.rateLimitedUntil", "time" to time)
                } else {
                    strings.t("companion.error.rateLimited")
                }
            }
            "PLUGIN_BUSY" -> {
                val count = details?.optJSONArray("runs")?.length() ?: 0
                if (count > 0) strings.plural("companion.error.pluginBusyRuns", count)
                else strings.t("companion.error.pluginBusy")
            }
            "INCOMPATIBLE_PLUGIN" -> strings.t("companion.error.incompatible", "reason" to message)
            "INVALID_WORKFLOW" -> strings.t("companion.error.invalidWorkflow", "message" to message)
            "CLIENT" -> strings.t("companion.error.generic", "message" to message)
            else -> message
        }
    }

    override fun toString(): String = "CompanionFailure($code, $status)"

    companion object {
        private val KEYS = mapOf(
            "NETWORK" to "companion.unreachable",
            "UNAUTHORIZED" to "companion.unauthorized",
            "MODULE_DISABLED" to "companion.moduleDisabled",
            "TIMEOUT" to "companion.error.timeout",
            "INVALID_RESPONSE" to "companion.error.invalidResponse",
            "SHUTTING_DOWN" to "companion.error.restarting",
            "READ_ONLY" to "companion.error.readOnly",
            "LIBRARY_READ_ONLY" to "companion.error.readOnly",
            "PAYLOAD_TOO_LARGE" to "companion.error.tooLarge",
            "INTEGRITY_MISMATCH" to "companion.error.integrity",
            "SHELL_STEPS_DISABLED" to "companion.error.shellSteps",
            "TAGS_UNAVAILABLE" to "companion.error.tagsUnavailable",
            "WORKFLOW_ID_TAKEN" to "companion.error.workflowIdTaken",
            "WORKFLOW_BUSY" to "companion.error.workflowBusy",
        )

        private fun of(code: String, message: String, status: Long, detailsJson: String?) =
            CompanionFailure(code, message, status.toInt(), detailsJson)

        /** The failure [error] stands for. */
        fun from(error: Throwable): CompanionFailure = when (error) {
            is CompanionFailure -> error
            is CompanionConnectionErrorException -> when (val e = error.error) {
                is CompanionConnectionError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionSetConnectionErrorException -> when (val e = error.error) {
                is CompanionSetConnectionError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionClearConnectionErrorException -> when (val e = error.error) {
                is CompanionClearConnectionError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionCapabilitiesErrorException -> when (val e = error.error) {
                is CompanionCapabilitiesError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionExploreErrorException -> when (val e = error.error) {
                is CompanionExploreError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionFeedErrorException -> when (val e = error.error) {
                is CompanionFeedError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionItemErrorException -> when (val e = error.error) {
                is CompanionItemError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionSearchErrorException -> when (val e = error.error) {
                is CompanionSearchError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionStationsErrorException -> when (val e = error.error) {
                is CompanionStationsError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is CompanionStationNextErrorException -> when (val e = error.error) {
                is CompanionStationNextError.CompanionError -> of(e.code, e.message, e.status, e.detailsJson)
            }
            is ApiException.NotSignedIn -> CompanionFailure("NOT_CONFIGURED", "Not signed in")
            else -> CompanionFailure("CLIENT", error.message ?: error.javaClass.simpleName)
        }
    }
}
