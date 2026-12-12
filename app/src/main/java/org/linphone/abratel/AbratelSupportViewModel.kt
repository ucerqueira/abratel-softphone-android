package org.linphone.abratel

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.lifecycle.MutableLiveData
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.json.JSONObject
import org.linphone.BuildConfig
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.core.Core
import org.linphone.core.RegistrationState
import org.linphone.core.tools.Log
import org.linphone.utils.LinphoneUtils

// Abratel: opens a support ticket in the portal from the Help screen.
// Only the typed text and the few fields below are sent: no logs, no configuration, no SIP password.
// The support key comes from the remote provisioning ([abratel] suporte_chave) and must never be logged.
class AbratelSupportViewModel : ViewModel() {
    companion object {
        private const val TAG = "[Abratel Support ViewModel]"

        private const val SUPPORT_URL = "https://portal.abratel.com.br/app/suporte"
        private const val TIMEOUT_MS = 10000

        const val PORTAL_TICKETS_URL = "https://portal.abratel.com.br/cliente#tickets"
        const val MESSAGE_MIN_LENGTH = 10
        const val MESSAGE_MAX_LENGTH = 2000

        @WorkerThread
        fun getSupportKey(core: Core): String {
            return core.config.getString("abratel", "suporte_chave", "").orEmpty().trim()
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

    // Number/extension the ticket is opened for (no server), empty if there is no account
    val extension = MutableLiveData<String>()

    init {
        coreContext.postOnCoreThread { core ->
            val identity = core.defaultAccount?.params?.identityAddress
            extension.postValue(LinphoneUtils.getDisplayableAddress(identity))
        }
    }

    @UiThread
    fun send(text: String) {
        val message = text.trim()
        if (message.length < MESSAGE_MIN_LENGTH || message.length > MESSAGE_MAX_LENGTH) return
        if (state.value is State.Sending || state.value is State.Done) return
        state.value = State.Sending

        val context = coreContext.context
        coreContext.postOnCoreThread { core ->
            val key = getSupportKey(core)
            val account = AbratelManualAccounts.abratelAccount(core) // never a manual account
            val info = JSONObject()
            info.put("ramal", account?.params?.identityAddress?.username.orEmpty())
            info.put("app", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
            info.put("android", Build.VERSION.RELEASE.orEmpty())
            info.put("aparelho", "${Build.MANUFACTURER} ${Build.MODEL}")
            info.put("registrado", account?.state == RegistrationState.Ok)
            info.put(
                "push",
                account != null && core.isPushNotificationAvailable && account.params.pushNotificationAllowed
            )
            info.put("rede", getNetworkType(context))
            val body = JSONObject()
            body.put("chave", key)
            body.put("mensagem", message)
            body.put("info", info)
            val payload = body.toString()

            viewModelScope.launch(Dispatchers.IO) {
                state.postValue(post(payload))
            }
        }
    }

    @WorkerThread
    private fun post(payload: String): State {
        try {
            // Never log the payload, it contains the support key
            val response = AbratelHttp.request(SUPPORT_URL, payload, TIMEOUT_MS)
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
