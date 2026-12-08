package github.realtvop.aonsoku.data.api

import java.io.IOException

/** Failure that the UI layer classifies like the web `AppRequestError`. */
sealed class ApiException(message: String, cause: Throwable? = null) : IOException(message, cause) {
    class NotSignedIn : ApiException("No stored credentials")

    class NetworkUnreachable(cause: Throwable?) :
        ApiException("The configured server is unreachable", cause)
}
