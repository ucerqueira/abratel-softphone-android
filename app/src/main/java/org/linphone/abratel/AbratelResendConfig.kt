package org.linphone.abratel

import android.app.Activity
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONObject
import org.linphone.BuildConfig
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.R
import org.linphone.core.tools.Log

// Abratel: "Receber nova configuração por e-mail" (setup dialog, Suporte form, account details).
// POST /app/reenviar {"chave": <[abratel] suporte_chave>, "plataforma": "android"}: the portal sends a new setup
// link to the company's REGISTERED e-mail (the app never sends any e-mail address) and answers with it masked.
// Without a support key (activation older than this feature) the portal page of a new activation is offered.
// The key is never logged.
object AbratelResendConfig {
    private const val TAG = "[Abratel Resend Config]"
    private const val TIMEOUT_MS = 20000

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private var running = false

    sealed class Result {
        class Sent(val maskedEmail: String) : Result()

        class Failed(val message: String?) : Result()

        class NoKey(val activationUrl: String) : Result()
    }

    // Only in the CI emulator test APK: a local mock instead of the portal (the real one sends real e-mails)
    @WorkerThread
    private fun url(): String {
        if (BuildConfig.ABRATEL_TEST_HTTP) {
            val test = coreContext.core.config.getString("abratel", "teste_reenviar_url", "").orEmpty().trim()
            if (test.isNotEmpty()) return test
        }
        return AbratelPortal.RESEND_URL
    }

    @UiThread
    fun request(activity: Activity) {
        if (running) return
        running = true
        coreContext.postOnCoreThread { core ->
            val key = AbratelSupportViewModel.getSupportKey(core)
            if (key.isEmpty()) {
                val activationUrl = AbratelPortal.activationUrl(core)
                running = false
                coreContext.postOnMainThread { show(activity, Result.NoKey(activationUrl)) }
                return@postOnCoreThread
            }
            val url = url()
            val payload = JSONObject().put("chave", key).put("plataforma", "android").toString()
            scope.launch {
                val result = post(url, payload)
                coreContext.postOnMainThread {
                    running = false
                    show(activity, result)
                }
            }
        }
    }

    @WorkerThread
    private fun post(url: String, payload: String): Result {
        try {
            val response = AbratelHttp.request(url, payload, TIMEOUT_MS)
            val json = try {
                JSONObject(response.body)
            } catch (e: Exception) {
                null
            }
            if (response.code in 200..299 && json != null && json.optBoolean("ok", false)) {
                return Result.Sent(json.optString("email", ""))
            }
            Log.w("$TAG New setup not sent, HTTP status is [${response.code}]")
            return Result.Failed(json?.optString("erro", "").orEmpty().trim().ifEmpty { null })
        } catch (e: Exception) {
            Log.w("$TAG New setup not requested: ${e.javaClass.simpleName}")
            return Result.Failed(null)
        }
    }

    @UiThread
    private fun show(activity: Activity, result: Result) {
        if (activity.isFinishing || activity.isDestroyed) return
        try {
            val builder = MaterialAlertDialogBuilder(activity).setTitle(R.string.abratel_resend_config)
            when (result) {
                is Result.Sent -> {
                    builder.setMessage(activity.getString(R.string.abratel_resend_config_sent, result.maskedEmail))
                        .setPositiveButton(R.string.abratel_support_close, null)
                }
                is Result.Failed -> {
                    builder.setMessage(result.message ?: activity.getString(R.string.abratel_resend_config_error))
                        .setPositiveButton(R.string.abratel_support_close, null)
                }
                is Result.NoKey -> {
                    builder.setMessage(R.string.abratel_resend_config_no_key)
                        .setPositiveButton(R.string.abratel_new_activation) { _, _ ->
                            AbratelPortal.open(activity, result.activationUrl)
                        }
                        .setNegativeButton(R.string.abratel_support_close, null)
                }
            }
            builder.show()
        } catch (e: Exception) {
            Log.e("$TAG Can't show result: $e")
        }
    }
}
