package org.linphone.abratel

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import androidx.annotation.AnyThread
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.core.net.toUri
import org.linphone.core.Core
import org.linphone.core.tools.Log

// Abratel: addresses of the customer portal used by the app, in one place.
// "New activation" deep link: the client portal (login with user/password + 2FA) opens directly at the
// "use on the phone" section of the extension, where a new QR code / setup e-mail is generated.
object AbratelPortal {
    private const val TAG = "[Abratel Portal]"

    const val PORTAL_URL = "https://portal.abratel.com.br/cliente"
    const val TICKETS_URL = "$PORTAL_URL#tickets"
    private const val ACTIVATION_URL_FORMAT = "$PORTAL_URL#ramais/%s/app-celular"

    const val SUPPORT_URL = "https://portal.abratel.com.br/app/suporte"
    const val RESEND_URL = "https://portal.abratel.com.br/app/reenviar"
    const val VERSION_URL = "https://portal.abratel.com.br/app/softphone-versao.json"

    private val EXTENSION_REGEX = Regex("^[A-Za-z0-9*+.-]{1,32}$")

    // "928_cel" / "928_app" / "928_pc" -> "928" (any trailing "_xxx" device suffix is removed)
    @AnyThread
    fun extensionFromUsername(username: String?): String {
        val user = username.orEmpty().trim()
        val index = user.lastIndexOf('_')
        return if (index > 0) user.substring(0, index) else user
    }

    // Deep link to the app activation of the extension, or the portal home when the extension is unknown
    @AnyThread
    fun activationUrl(extension: String?): String {
        val ext = extension.orEmpty().trim()
        if (ext.isEmpty() || !EXTENSION_REGEX.matches(ext)) return PORTAL_URL
        return ACTIVATION_URL_FORMAT.format(ext)
    }

    // Extension of the Abratel account of this phone (never a manual account), empty when there is none
    @WorkerThread
    fun abratelExtension(core: Core): String {
        val account = AbratelManualAccounts.abratelAccount(core)
        return extensionFromUsername(account?.params?.identityAddress?.username)
    }

    @WorkerThread
    fun activationUrl(core: Core): String {
        return activationUrl(abratelExtension(core))
    }

    // Opens a portal page in the browser (or in the Abratel portal app when installed, it handles these links).
    // Only plain ACTION_VIEW + CATEGORY_BROWSABLE, never a chooser nor a share intent.
    @UiThread
    fun open(context: Context, url: String): Boolean {
        val intent = Intent(Intent.ACTION_VIEW, url.toUri())
        intent.addCategory(Intent.CATEGORY_BROWSABLE)
        if (context !is android.app.Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(intent)
            true
        } catch (anfe: ActivityNotFoundException) {
            Log.e("$TAG No browser to open the portal: $anfe")
            false
        } catch (e: Exception) {
            Log.e("$TAG Can't open the portal: $e")
            false
        }
    }
}
