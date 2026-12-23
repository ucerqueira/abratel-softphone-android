package org.linphone.abratel

import android.app.Dialog
import android.os.SystemClock
import android.util.Xml
import android.view.LayoutInflater
import android.widget.TextView
import androidx.annotation.AnyThread
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.MutableLiveData
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import java.io.StringReader
import org.linphone.BuildConfig
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.LinphoneApplication.Companion.corePreferences
import org.linphone.R
import org.linphone.core.Account
import org.linphone.core.Core
import org.linphone.core.Factory
import org.linphone.core.RegistrationState
import org.linphone.core.tools.Log
import org.linphone.utils.Event
import org.xmlpull.v1.XmlPullParser

// Abratel 68: activation of an extension by the link of the portal (button of the e-mail page, QR code or link).
//
// Until 67 the link was handed to the SDK ("remote provisioning"): the Core was stopped and started again, the
// SDK downloaded the file and MERGED it into its configuration, by position ("auth_info_<n>" / "proxy_<n>").
// Two problems came from that:
// - a password of the same extension left in another position stayed there and was the one used to answer the
//   PABX (the SDK takes the first that matches): the activation said "applied" and the extension never registered;
// - the whole Core was restarted, the user saw nothing in the meantime and thought the app had frozen.
//
// Now a link of the portal (/app/sp/<64 hex>) is downloaded by the app itself and applied through the API, without
// restarting the Core: the credentials of the file REPLACE every stored credential of the same user (same realm or
// same server), the account of the same identity is updated in place (never two accounts for one extension) and the
// registration starts at once. A waiting dialog stays on screen from the link to the answer of the PABX.
// Other links (not from the portal) still go through the SDK, as before, with the same waiting dialog.
//
// Every step is timed in the log ("activation +<ms> <step>", logcat tag AbratelSoftphone and in the app log).
object AbratelActivation {
    private const val TAG = "[Abratel Activation]"
    private const val LOGCAT_TAG = "AbratelSoftphone"

    private const val DOWNLOAD_TIMEOUT_MS = 15000
    private const val REGISTRATION_WAIT_MS = 20000L
    private const val LEGACY_WAIT_MS = 45000L
    private const val SAME_LINK_COOLDOWN_MS = 8000L

    private val PORTAL_LINK = Regex("^https?://[^/]+/app/sp/[0-9a-f]{64}(\\?.*)?$")

    // True from the moment the link arrives until the extension answers (or the activation fails)
    val working = MutableLiveData(false)

    @Volatile private var busy = false
    @Volatile private var startedAt = 0L
    @Volatile private var generation = 0
    private var lastUrl = ""
    private var lastUrlAt = 0L
    private var pendingAccount: Account? = null
    private var legacy = false

    class Credentials(
        val username: String,
        val userId: String,
        val ha1: String,
        val password: String,
        val realm: String,
        val domain: String,
        val algorithm: String
    )

    @AnyThread
    fun isPortalLink(url: String): Boolean = PORTAL_LINK.matches(url)

    @AnyThread
    private fun mark(step: String) {
        val elapsed = SystemClock.elapsedRealtime() - startedAt
        android.util.Log.i(LOGCAT_TAG, "activation +$elapsed ms $step")
        Log.i("$TAG +$elapsed ms $step")
    }

    // Shows the waiting dialog in this activity while an activation is running
    @UiThread
    fun bind(activity: AppCompatActivity) {
        var dialog: Dialog? = null
        working.observe(activity) { on ->
            if (on == true) {
                if (dialog == null && !activity.isFinishing && !activity.isDestroyed) {
                    try {
                        val builder = MaterialAlertDialogBuilder(activity)
                        val view = LayoutInflater.from(builder.context).inflate(R.layout.abratel_wait_view, null)
                        view.findViewById<TextView>(R.id.abratel_wait_title).setText(R.string.abratel_activation_wait_title)
                        view.findViewById<TextView>(R.id.abratel_wait_subtitle).setText(R.string.abratel_activation_wait_subtitle)
                        dialog = builder.setView(view).setCancelable(false).create().also {
                            it.setCanceledOnTouchOutside(false)
                            it.show()
                        }
                    } catch (e: Exception) {
                        Log.e("$TAG Can't show the waiting dialog: $e")
                        dialog = null
                    }
                }
            } else {
                try {
                    dialog?.dismiss()
                } catch (_: Exception) {
                }
                dialog = null
            }
        }
        activity.lifecycle.addObserver(object : androidx.lifecycle.DefaultLifecycleObserver {
            override fun onDestroy(owner: androidx.lifecycle.LifecycleOwner) {
                try {
                    dialog?.dismiss()
                } catch (_: Exception) {
                }
                dialog = null
            }
        })
    }

    // onApplied (Core thread): true when the configuration is in the app (the extension is still registering),
    // false with the text to show when it could not be applied. Null = the messages are shown as toasts here.
    @AnyThread
    fun start(url: String, onApplied: ((ok: Boolean, errorMessage: Int) -> Unit)? = null) {
        val now = SystemClock.elapsedRealtime()
        synchronized(this) {
            if (busy) {
                Log.w("$TAG An activation is already running, ignoring this link")
                return
            }
            if (url == lastUrl && now - lastUrlAt < SAME_LINK_COOLDOWN_MS) {
                Log.w("$TAG Same link received again right away, ignoring it")
                return
            }
            busy = true
            lastUrl = url
            lastUrlAt = now
            startedAt = now
            generation++
        }
        val myGeneration = generation
        working.postValue(true)
        mark("link received (${if (isPortalLink(url)) "portal link, applied by the app" else "other link, applied by the SDK"})")

        if (!isPortalLink(url)) {
            startLegacy(url, myGeneration)
            return
        }

        Thread {
            var code = 0
            var body = ""
            try {
                val response = AbratelHttp.request(
                    url,
                    null,
                    DOWNLOAD_TIMEOUT_MS,
                    accept = "application/xml",
                    userAgent = "AbratelPhone/${BuildConfig.VERSION_NAME} (Android) LinphoneSDK"
                )
                code = response.code
                body = response.body
            } catch (e: Exception) {
                Log.e("$TAG Download failed: ${e.javaClass.simpleName}")
            }
            mark("download finished (HTTP $code, ${body.length} characters)")
            coreContext.postOnCoreThread { core ->
                if (code != 200 || body.isEmpty()) {
                    fail(
                        when (code) {
                            410, 404 -> R.string.abratel_activation_link_used
                            0 -> R.string.abratel_activation_no_connection
                            else -> R.string.abratel_qr_code_expired_or_invalid
                        },
                        "download HTTP $code",
                        onApplied
                    )
                    return@postOnCoreThread
                }
                val account = try {
                    applyConfig(core, parse(body))
                } catch (e: Exception) {
                    Log.e("$TAG Can't apply the configuration: $e")
                    null
                }
                if (account == null) {
                    fail(R.string.abratel_qr_code_expired_or_invalid, "file without a valid account", onApplied)
                    return@postOnCoreThread
                }
                mark("configuration applied, registering")
                android.util.Log.i(LOGCAT_TAG, "activation state [Applied]")
                corePreferences.firstLaunch = false
                coreContext.provisioningAppliedEvent.postValue(Event(true))
                AbratelCompanyContacts.refreshOnCoreThread(core, 0L)
                onApplied?.invoke(true, 0)

                if (!account.params.isRegisterEnabled) {
                    finish()
                    coreContext.showGreenToastEvent.postValue(
                        Event(Pair(R.string.remote_provisioning_config_applied_toast, R.drawable.smiley))
                    )
                    return@postOnCoreThread
                }
                pendingAccount = account
                if (account.state == RegistrationState.Ok || account.state == RegistrationState.Failed) {
                    // Account updated in place (same server, new password): nothing else would make it register again
                    account.refreshRegister()
                }
                coreContext.postOnCoreThreadDelayed({
                    if (busy && generation == myGeneration) {
                        mark("no answer from the PABX after $REGISTRATION_WAIT_MS ms, the app keeps trying")
                        finish()
                        coreContext.showGreenToastEvent.postValue(
                            Event(Pair(R.string.abratel_activation_still_connecting, R.drawable.clock))
                        )
                    }
                }, REGISTRATION_WAIT_MS)
            }
        }.start()
    }

    @WorkerThread
    private fun fail(message: Int, reason: String, onApplied: ((Boolean, Int) -> Unit)?) {
        mark("failed: $reason")
        android.util.Log.i(LOGCAT_TAG, "activation state [Failed]")
        finish()
        if (onApplied != null) {
            onApplied.invoke(false, message)
        } else {
            coreContext.showRedToastEvent.postValue(Event(Pair(message, R.drawable.warning_circle)))
        }
    }

    @AnyThread
    private fun finish() {
        pendingAccount = null
        legacy = false
        busy = false
        working.postValue(false)
    }

    // Called by the Core listener of CoreContext
    @WorkerThread
    fun onRegistrationState(core: Core, account: Account, state: RegistrationState?) {
        if (!busy || pendingAccount != account) return
        when (state) {
            RegistrationState.Ok -> {
                mark("registered")
                val extension = AbratelPortal.extensionFromUsername(account.params.identityAddress?.username)
                finish()
                coreContext.abratelShowFormattedGreenToastEvent.postValue(
                    Event(
                        Pair(
                            coreContext.context.getString(R.string.abratel_reconnect_ok, extension),
                            R.drawable.smiley
                        )
                    )
                )
            }
            RegistrationState.Failed -> {
                val code = account.errorInfo?.protocolCode ?: 0
                mark("registration failed (SIP $code)")
                if (code == 401 || code == 403 || code == 404) {
                    finish()
                    coreContext.showRedToastEvent.postValue(
                        Event(Pair(R.string.abratel_activation_refused, R.drawable.warning_circle))
                    )
                }
                // Any other failure (network, timeout): the SDK tries again, the dialog waits for it
            }
            else -> {}
        }
    }

    // ---------------------------------------------------------------------------------------------------------
    // Links that are not from the portal: the SDK downloads and merges the file (Core restarted), as before

    private fun startLegacy(url: String, myGeneration: Int) {
        legacy = true
        coreContext.postOnCoreThread { core ->
            core.provisioningUri = url
            Log.w("$TAG Remote provisioning URL set, restarting Core now")
            core.stop()
            mark("Core stopped")
            core.start()
            mark("Core start requested")
        }
        coreContext.postOnCoreThreadDelayed({
            if (busy && legacy && generation == myGeneration) {
                mark("SDK provisioning gave no answer after $LEGACY_WAIT_MS ms")
                finish()
            }
        }, LEGACY_WAIT_MS)
    }

    @WorkerThread
    fun onLegacyConfiguringDone(successful: Boolean) {
        if (!busy || !legacy) return
        mark("SDK provisioning ${if (successful) "successful" else "failed"}")
        finish()
    }

    // ---------------------------------------------------------------------------------------------------------

    // <config><section name="..."><entry name="...">value</entry></section></config>
    @AnyThread
    fun parse(xml: String): Map<String, Map<String, String>> {
        val sections = LinkedHashMap<String, LinkedHashMap<String, String>>()
        val parser = Xml.newPullParser()
        parser.setFeature(XmlPullParser.FEATURE_PROCESS_NAMESPACES, false)
        parser.setInput(StringReader(xml))
        var section: LinkedHashMap<String, String>? = null
        var entry: String? = null
        val text = StringBuilder()
        var event = parser.eventType
        while (event != XmlPullParser.END_DOCUMENT) {
            when (event) {
                XmlPullParser.START_TAG -> when (parser.name) {
                    "section" -> {
                        val name = parser.getAttributeValue(null, "name").orEmpty()
                        section = sections.getOrPut(name) { LinkedHashMap() }
                    }
                    "entry" -> {
                        entry = parser.getAttributeValue(null, "name")
                        text.setLength(0)
                    }
                }
                XmlPullParser.TEXT -> if (entry != null) text.append(parser.text)
                XmlPullParser.END_TAG -> when (parser.name) {
                    "entry" -> {
                        val name = entry
                        if (name != null && section != null) section[name] = text.toString().trim()
                        entry = null
                    }
                    "section" -> section = null
                }
            }
            event = parser.next()
        }
        return sections
    }

    private fun sameText(a: String?, b: String?): Boolean {
        return !a.isNullOrEmpty() && !b.isNullOrEmpty() && a.equals(b, ignoreCase = true)
    }

    // The credentials of the file replace EVERY stored credential of the same user on the same server (same realm
    // or same domain, or a credential that names neither): the SDK answers the PABX with the first one that
    // matches, an old one left behind made the registration fail with 401 for ever.
    @WorkerThread
    fun replaceCredentials(core: Core, credentials: Credentials): Int {
        var removed = 0
        for (old in core.authInfoList) {
            if (!sameText(old.username, credentials.username)) continue
            val sameServer = sameText(old.realm, credentials.realm) || sameText(old.domain, credentials.domain) ||
                (old.realm.isNullOrEmpty() && old.domain.isNullOrEmpty())
            if (sameServer) {
                core.removeAuthInfo(old)
                removed++
            }
        }
        val authInfo = Factory.instance().createAuthInfo(
            credentials.username,
            credentials.userId.ifEmpty { null },
            credentials.password.ifEmpty { null },
            credentials.ha1.ifEmpty { null },
            credentials.realm.ifEmpty { null },
            credentials.domain.ifEmpty { null },
            credentials.algorithm.ifEmpty { null }
        )
        core.addAuthInfo(authInfo)
        // Never the values, only how many
        Log.i("$TAG Credentials of the activation stored, [$removed] older one(s) of the same user removed")
        android.util.Log.i(LOGCAT_TAG, "activation credentials replaced [$removed] older one(s)")
        return removed
    }

    @WorkerThread
    private fun applyConfig(core: Core, sections: Map<String, Map<String, String>>): Account? {
        val proxy = sections.entries.firstOrNull { it.key.startsWith("proxy_") }?.value ?: return null
        val auth = sections.entries.firstOrNull { it.key.startsWith("auth_info_") }?.value

        val identity = core.interpretUrl(proxy["reg_identity"].orEmpty(), false) ?: return null
        val username = identity.username.orEmpty()
        val domain = identity.domain.orEmpty()
        if (username.isEmpty() || domain.isEmpty()) return null
        val server = core.interpretUrl(proxy["reg_proxy"].orEmpty(), false) ?: return null
        val route = proxy["reg_route"]?.let { if (it.isEmpty()) null else core.interpretUrl(it, false) }

        // Settings that are not an account: [abratel] support key, [ui] company contacts address, [sip] DTMF mode...
        for ((name, entries) in sections) {
            if (name.startsWith("proxy_") || name.startsWith("auth_info_")) continue
            for ((key, value) in entries) {
                if (name == "sip" && key == "default_proxy") continue
                core.config.setString(name, key, value)
            }
        }
        sections["sip"]?.get("use_info")?.let { core.useInfoForDtmf = it == "1" }
        sections["sip"]?.get("use_rfc2833")?.let { core.useRfc2833ForDtmf = it == "1" }

        if (auth != null && !auth["username"].isNullOrEmpty()) {
            replaceCredentials(
                core,
                Credentials(
                    auth["username"].orEmpty(),
                    auth["userid"].orEmpty(),
                    auth["ha1"].orEmpty(),
                    auth["passwd"].orEmpty(),
                    auth["realm"].orEmpty(),
                    auth["domain"].orEmpty(),
                    auth["algorithm"].orEmpty()
                )
            )
        }

        // One account per extension: the last account of this identity is updated, older copies are removed
        val key = "$username@$domain".lowercase()
        val same = core.accountList.filter {
            val address = it.params.identityAddress
            "${address?.username}@${address?.domain}".lowercase() == key
        }
        val existing = same.lastOrNull()
        for (copy in same.dropLast(1)) {
            Log.w("$TAG Removing an older copy of the account [$key]")
            if (core.defaultAccount == copy) core.defaultAccount = existing
            core.removeAccount(copy)
        }

        val params = existing?.params?.clone() ?: core.createAccountParams()
        // A name chosen by the user for this account ("Nome da conta") is kept
        val oldName = existing?.params?.identityAddress?.displayName
        if (!oldName.isNullOrEmpty()) identity.displayName = oldName
        params.identityAddress = identity
        params.serverAddress = server
        params.routesAddresses = if (route != null) arrayOf(route) else arrayOf<org.linphone.core.Address>()
        proxy["reg_expires"]?.toIntOrNull()?.let { if (it > 0) params.expires = it }
        params.isRegisterEnabled = proxy["reg_sendregister"] != "0"
        params.pushNotificationAllowed = proxy["push_notification_allowed"] == "1"
        params.remotePushNotificationAllowed = proxy["remote_push_notification_allowed"] == "1"

        val account = if (existing != null) {
            existing.params = params
            Log.i("$TAG Account [$key] updated in place")
            existing
        } else {
            val created = core.createAccount(params)
            core.addAccount(created)
            Log.i("$TAG Account [$key] added")
            created
        }
        // The extension just activated is the one in use (its state shows at the top of the Dial screen); the others
        // stay in the side menu
        if (core.defaultAccount != account) core.defaultAccount = account
        val copies = core.accountList.count {
            val address = it.params.identityAddress
            (address?.username + "@" + address?.domain).lowercase() == key
        }
        val what = if (existing != null) "updated" else "added"
        android.util.Log.i(LOGCAT_TAG, "activation account [$what] accounts [${core.accountList.size}] same identity [$copies]")
        coreContext.abratelEnablePushNotifications()
        core.config.sync()
        return account
    }
}
