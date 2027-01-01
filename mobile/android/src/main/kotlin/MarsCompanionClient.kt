package app.mars.companion

import java.net.HttpURLConnection
import java.net.URL

/**
 * Original Mars Android Companion API client targeting Mars Host protocol v1
 * (pairing, project/thread discovery, idempotent runs, event replay, approvals, cancellation).
 */
class MarsCompanionClient(
    private val baseUrl: String,
    private val token: String? = null
) {
    fun request(path: String, method: String = "GET", jsonBody: String? = null): Pair<Int, String> {
        val conn = URL(baseUrl.trimEnd('/') + path).openConnection() as HttpURLConnection
        conn.requestMethod = method
        conn.setRequestProperty("X-Mars-Protocol", "1")
        conn.setRequestProperty("Content-Type", "application/json")
        if (!token.isNullOrEmpty()) {
            conn.setRequestProperty("Authorization", "Bearer $token")
        }
        if (jsonBody != null) {
            conn.doOutput = true
            conn.outputStream.use { it.write(jsonBody.toByteArray(Charsets.UTF_8)) }
        }
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val body = stream?.bufferedReader()?.use { it.readText() } ?: ""
        return Pair(code, body)
    }
}
