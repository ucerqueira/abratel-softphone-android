package org.linphone.abratel

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.util.Base64
import androidx.annotation.AnyThread
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.lifecycle.MutableLiveData
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.GZIPOutputStream
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import org.linphone.BuildConfig
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.core.Call
import org.linphone.core.Core
import org.linphone.core.RegistrationState
import org.linphone.core.tools.Log

// Abratel: "Suporte" form of the side menu, opens a ticket in the portal (POST /app/suporte).
// Sent: subject, message, contact name and e-mail (mandatory since 66), optional phone, a few facts about the phone
// (extension/device, accounts, app and Android version, last 30 dialed numbers) and, always, the app configuration
// (passwords, keys and tokens removed here, before anything leaves the phone) and the latest app log (gzip).
// Never the SIP password.
// The support key comes from the activation ([abratel] suporte_chave) and is never logged.
class AbratelSupportViewModel : ViewModel() {
    companion object {
        private const val TAG = "[Abratel Support ViewModel]"

        private const val TIMEOUT_MS = 30000

        const val MESSAGE_MIN_LENGTH = 10
        const val MESSAGE_MAX_LENGTH = 2000

        // Portal limits: 4 attachments, 1.5 MB each, 3 MB in total (decoded)
        private const val MAX_CONFIG_BYTES = 512 * 1024
        private const val MAX_LOG_GZ_BYTES = 1300 * 1024
        private const val MAX_LOG_TEXT_CHARS = 12 * 1024 * 1024

        @WorkerThread
        fun getSupportKey(core: Core): String {
            return core.config.getString("abratel", "suporte_chave", "").orEmpty().trim()
        }

        // Entries whose value is a secret (or holds one): passwords, ha1, keys, tokens, provisioning / contacts links
        private val SECRET_KEY = Regex(
            "passw|ha1|secret|token|chave|key|contacts_url|config-uri|config_uri|provisioning|prid|param",
            RegexOption.IGNORE_CASE
        )
        private val LOG_SECRETS = listOf(
            Regex("(pn-(?:prid|param)=)[^;>\\s\"]+", RegexOption.IGNORE_CASE) to "$1***",
            Regex("(/app/(?:sp|spa|contatos|entrar)/)[^\\s\"'\\]>]+", RegexOption.IGNORE_CASE) to "$1***",
            Regex("(linphone-config:)\\S+", RegexOption.IGNORE_CASE) to "$1***",
            Regex(
                "((?:passwd|password|ha1|suporte_chave|access_token|refresh_token|abratel_contacts_url)\\s*[=:]\\s*)\\S+",
                RegexOption.IGNORE_CASE
            ) to "$1***"
        )

        // linphonerc without any secret value (done on the phone; the portal masks them again on its side)
        @AnyThread
        fun sanitizeConfig(config: String): String {
            val out = StringBuilder()
            for (line in config.lines()) {
                val trimmed = line.trimStart()
                val equals = line.indexOf('=')
                if (equals > 0 && !trimmed.startsWith("[") && !trimmed.startsWith("#") &&
                    SECRET_KEY.containsMatchIn(line.substring(0, equals))
                ) {
                    out.append(line.substring(0, equals)).append("=***\n")
                } else {
                    out.append(scrubLog(line)).append('\n')
                }
            }
            return out.toString()
        }

        @AnyThread
        fun scrubLog(text: String): String {
            var result = text
            for ((regex, replacement) in LOG_SECRETS) result = regex.replace(result, replacement)
            return result
        }
    }

    sealed class State {
        object Editing : State()

        object Sending : State()

        // message is the text sent by the portal, null for the generic "couldn't send" text
        class Failed(val message: String?) : State()

        class Done(val ticketNumber: String) : State()
    }

    val state = MutableLiveData<State>(State.Editing)

    // Extension the ticket is opened for (no server), empty if there is no account
    val extension = MutableLiveData<String>()

    // null while unknown; false = this activation has no support key (a new activation is needed)
    val hasKey = MutableLiveData<Boolean?>(null)

    // Portal page where a new activation of this extension is generated
    val activationUrl = MutableLiveData(AbratelPortal.PORTAL_URL)

    init {
        coreContext.postOnCoreThread { core ->
            extension.postValue(AbratelPortal.abratelExtension(core))
            hasKey.postValue(getSupportKey(core).isNotEmpty())
            activationUrl.postValue(AbratelPortal.activationUrl(core))
        }
    }

    @UiThread
    fun send(subject: String, text: String, contactName: String, contactEmail: String, contactPhone: String) {
        val message = text.trim()
        if (message.length < MESSAGE_MIN_LENGTH || message.length > MESSAGE_MAX_LENGTH) return
        if (contactName.isBlank() || contactEmail.isBlank()) return
        if (state.value is State.Sending || state.value is State.Done) return
        state.value = State.Sending

        val context = coreContext.context
        coreContext.postOnCoreThread { core ->
            val key = getSupportKey(core)
            val account = AbratelManualAccounts.abratelAccount(core) // never a manual account
            val extension = AbratelPortal.extensionFromUsername(account?.params?.identityAddress?.username)
            // Abratel 66: same facts as the Windows app ("versao" is the integer version, the portal requires the
            // contact name and e-mail from 65 on), plus the accounts and the last 30 dialed numbers
            val info = JSONObject()
            info.put("ramal", extension)
            info.put("dispositivo", account?.params?.identityAddress?.username.orEmpty())
            info.put("app", BuildConfig.VERSION_NAME)
            info.put("versao", BuildConfig.VERSION_NAME)
            info.put("versionCode", BuildConfig.VERSION_CODE)
            info.put("android", Build.VERSION.RELEASE.orEmpty())
            info.put("aparelho", "${Build.MANUFACTURER} ${Build.MODEL}")
            info.put("registrado", account?.state == RegistrationState.Ok)
            info.put(
                "push",
                account != null && core.isPushNotificationAvailable && account.params.pushNotificationAllowed
            )
            info.put("rede", getNetworkType(context))
            info.put("contas", accountsInfo(core))
            info.put("discados", lastDialed(core, 30))
            val body = JSONObject()
            body.put("chave", key)
            body.put("assunto", subject.trim().take(80))
            body.put("mensagem", message)
            val contact = JSONObject().put("nome", contactName.trim().take(60)).put("email", contactEmail.trim().take(120))
            if (contactPhone.isNotBlank()) contact.put("telefone", contactPhone.trim().take(20))
            body.put("contato", contact)
            body.put("plataforma", "android")
            body.put("info", info)
            body.put("enviarConfig", true)
            val config = core.config.dump().orEmpty()

            viewModelScope.launch(Dispatchers.IO) {
                body.put("anexos", buildAttachments(context, config))
                state.postValue(post(body.toString()))
            }
        }
    }

    // Every account of the app: name shown, user, domain, registered (never a password)
    @WorkerThread
    private fun accountsInfo(core: Core): JSONArray {
        val list = JSONArray()
        for (account in core.accountList) {
            val identity = account.params.identityAddress ?: continue
            list.put(
                JSONObject()
                    .put("nome", identity.displayName.orEmpty().ifEmpty { identity.username.orEmpty() })
                    .put("usuario", identity.username.orEmpty())
                    .put("dominio", identity.domain.orEmpty())
                    .put("registrado", account.state == RegistrationState.Ok)
                    .put("padrao", core.defaultAccount == account)
            )
        }
        return list
    }

    // Last outgoing calls, newest first: number, when (UTC, ISO 8601), duration (s) and how it ended
    @WorkerThread
    private fun lastDialed(core: Core, max: Int): JSONArray {
        val list = JSONArray()
        val iso = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US)
        iso.timeZone = java.util.TimeZone.getTimeZone("UTC")
        val logs = core.callLogs.filter { it.dir == Call.Dir.Outgoing }.sortedByDescending { it.startDate }
        for (log in logs.take(max)) {
            var status = when (log.status) {
                Call.Status.Success -> "atendida"
                Call.Status.Aborted -> "cancelada"
                Call.Status.Missed -> "nao_atendida"
                Call.Status.Declined -> "recusada"
                Call.Status.EarlyAborted -> "cancelada_cedo"
                Call.Status.AcceptedElsewhere -> "atendida_em_outro"
                Call.Status.DeclinedElsewhere -> "recusada_em_outro"
                else -> "outro"
            }
            val code = log.errorInfo?.protocolCode ?: 0
            if (code >= 300) status += " ($code)"
            list.put(
                JSONObject()
                    .put("numero", log.remoteAddress.username.orEmpty())
                    .put("quando", iso.format(java.util.Date(log.startDate * 1000)))
                    .put("duracao", log.duration)
                    .put("status", status)
            )
        }
        return list
    }

    @WorkerThread
    private fun buildAttachments(context: Context, config: String): JSONArray {
        val attachments = JSONArray()
        try {
            val sanitized = sanitizeConfig(config).toByteArray(Charsets.UTF_8)
            val bytes = if (sanitized.size > MAX_CONFIG_BYTES) sanitized.copyOf(MAX_CONFIG_BYTES) else sanitized
            if (bytes.isNotEmpty()) {
                attachments.put(
                    JSONObject().put("nome", "linphonerc.txt")
                        .put("conteudo", Base64.encodeToString(bytes, Base64.NO_WRAP))
                        .put("tipo", "text/plain")
                )
            }
        } catch (e: Exception) {
            Log.w("$TAG Configuration not attached: ${e.javaClass.simpleName}")
        }
        try {
            val log = readLogs(context)
            if (log.isNotEmpty()) {
                var text = scrubLog(log)
                var gz = gzip(text)
                // Keep the most recent part when it is too big for the portal
                while (gz.size > MAX_LOG_GZ_BYTES && text.length > 1024) {
                    text = text.substring(text.length / 2)
                    gz = gzip(text)
                }
                if (gz.size <= MAX_LOG_GZ_BYTES) {
                    attachments.put(
                        JSONObject().put("nome", "log.gz")
                            .put("conteudo", Base64.encodeToString(gz, Base64.NO_WRAP))
                            .put("tipo", "application/gzip")
                    )
                }
            }
        } catch (e: Exception) {
            Log.w("$TAG Log not attached: ${e.javaClass.simpleName}")
        }
        return attachments
    }

    // App log files (log collection in the app files folder), oldest first, at most the last 12 M characters
    @WorkerThread
    private fun readLogs(context: Context): String {
        val files = context.filesDir.listFiles { file -> file.isFile && file.name.endsWith(".log") }
            .orEmpty().sortedBy { it.lastModified() }
        if (files.isEmpty()) return ""
        val text = StringBuilder()
        for (file in files) {
            text.append("===== ").append(file.name).append(" =====\n")
            text.append(readTail(file, MAX_LOG_TEXT_CHARS))
            if (text.length > MAX_LOG_TEXT_CHARS) text.delete(0, text.length - MAX_LOG_TEXT_CHARS)
        }
        return text.toString()
    }

    @WorkerThread
    private fun readTail(file: File, maxBytes: Int): String {
        val length = file.length()
        file.inputStream().use { input ->
            if (length > maxBytes) input.skip(length - maxBytes)
            return input.readBytes().toString(Charsets.UTF_8)
        }
    }

    @WorkerThread
    private fun gzip(text: String): ByteArray {
        val output = ByteArrayOutputStream()
        GZIPOutputStream(output).use { it.write(text.toByteArray(Charsets.UTF_8)) }
        return output.toByteArray()
    }

    @WorkerThread
    private fun post(payload: String): State {
        try {
            // Never log the payload, it contains the support key
            val response = AbratelHttp.request(AbratelPortal.SUPPORT_URL, payload, TIMEOUT_MS)
            val json = try {
                JSONObject(response.body)
            } catch (e: Exception) {
                null
            }
            if (response.code in 200..299 && json != null && json.optBoolean("ok", false)) {
                return State.Done(json.optString("numero", ""))
            }
            Log.w("$TAG Ticket not opened, HTTP status is [${response.code}]")
            val error = json?.optString("erro", "").orEmpty().trim()
            return State.Failed(error.ifEmpty { null })
        } catch (e: Exception) {
            Log.w("$TAG Ticket not sent: ${e.javaClass.simpleName}")
            return State.Failed(null)
        }
    }

    // "wifi", "movel" (mobile data) or "sem" (no network)
    private fun getNetworkType(context: Context): String {
        try {
            val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val capabilities = manager.getNetworkCapabilities(manager.activeNetwork ?: return "sem") ?: return "sem"
            return if (capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) "movel" else "wifi"
        } catch (e: Exception) {
            return "sem"
        }
    }
}
