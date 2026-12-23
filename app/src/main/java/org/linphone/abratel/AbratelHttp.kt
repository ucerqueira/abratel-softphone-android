package org.linphone.abratel

import android.os.Build
import androidx.annotation.WorkerThread
import java.net.HttpURLConnection
import java.net.URL
import org.linphone.BuildConfig

// Abratel: minimal HTTPS JSON client for the portal (update notice, support ticket and company contacts), no extra library.
// Blocking: never call it from the main thread nor from the Core thread.
object AbratelHttp {
    private const val MAX_RESPONSE_CHARS = 64 * 1024

    class Response(val code: Int, val body: String)

    // Only in the test APK of the CI emulator (-PabratelTeste=1, see app/build.gradle.kts), where 10.0.2.2 is
    // the machine running the emulator: plain HTTP is accepted for that single address. In the APKs that go to
    // customers BuildConfig.ABRATEL_TEST_HTTP is false (this code is removed by the compiler) and there is no
    // network security configuration: HTTPS only.
    private fun isEmulatorTestUrl(url: String): Boolean {
        if (!BuildConfig.ABRATEL_TEST_HTTP) return false
        return url.startsWith("http://10.0.2.2:") && (Build.HARDWARE == "ranchu" || Build.HARDWARE == "goldfish")
    }

    // GET when jsonBody is null, POST otherwise. Throws on any network error or non HTTPS URL.
    @WorkerThread
    fun request(
        url: String,
        jsonBody: String?,
        timeoutMs: Int,
        maxResponseChars: Int = MAX_RESPONSE_CHARS,
        accept: String = "application/json",
        userAgent: String? = null
    ): Response {
        if (!url.startsWith("https://") && !isEmulatorTestUrl(url)) throw IllegalArgumentException("HTTPS only")

        val connection = URL(url).openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = timeoutMs
            connection.readTimeout = timeoutMs
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.setRequestProperty("Accept", accept)
            if (userAgent != null) connection.setRequestProperty("User-Agent", userAgent)
            if (jsonBody != null) {
                connection.requestMethod = "POST"
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.outputStream.use { it.write(jsonBody.toByteArray(Charsets.UTF_8)) }
            }

            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.use { input ->
                val buffer = CharArray(8192)
                val reader = input.reader(Charsets.UTF_8)
                val text = StringBuilder()
                while (text.length < maxResponseChars) {
                    val read = reader.read(buffer, 0, minOf(buffer.size, maxResponseChars - text.length))
                    if (read == -1) break
                    text.append(buffer, 0, read)
                }
                text.toString()
            }.orEmpty()
            return Response(code, body)
        } finally {
            connection.disconnect()
        }
    }
}
