package org.linphone.abratel

import androidx.annotation.WorkerThread
import java.net.URL
import javax.net.ssl.HttpsURLConnection

// Abratel: minimal HTTPS JSON client for the portal (update notice and support ticket), no extra library.
// Blocking: never call it from the main thread nor from the Core thread.
object AbratelHttp {
    private const val MAX_RESPONSE_CHARS = 64 * 1024

    class Response(val code: Int, val body: String)

    // GET when jsonBody is null, POST otherwise. Throws on any network error or non HTTPS URL.
    @WorkerThread
    fun request(url: String, jsonBody: String?, timeoutMs: Int): Response {
        if (!url.startsWith("https://")) throw IllegalArgumentException("HTTPS only")

        val connection = URL(url).openConnection() as HttpsURLConnection
        try {
            connection.connectTimeout = timeoutMs
            connection.readTimeout = timeoutMs
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.setRequestProperty("Accept", "application/json")
            if (jsonBody != null) {
                connection.requestMethod = "POST"
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.outputStream.use { it.write(jsonBody.toByteArray(Charsets.UTF_8)) }
            }

            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.use { input ->
                val buffer = CharArray(MAX_RESPONSE_CHARS)
                val reader = input.reader(Charsets.UTF_8)
                var total = 0
                while (total < buffer.size) {
                    val read = reader.read(buffer, total, buffer.size - total)
                    if (read == -1) break
                    total += read
                }
                String(buffer, 0, total)
            }.orEmpty()
            return Response(code, body)
        } finally {
            connection.disconnect()
        }
    }
}
