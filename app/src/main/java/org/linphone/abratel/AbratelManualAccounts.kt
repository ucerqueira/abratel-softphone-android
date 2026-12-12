package org.linphone.abratel

import androidx.annotation.WorkerThread
import java.security.MessageDigest
import org.linphone.core.Account
import org.linphone.core.Address
import org.linphone.core.Core

// Abratel: accounts typed by hand in the app ("Add manual account": any SIP server, user and password known
// by whoever typed them), as opposed to the Abratel extension, which only comes from the activation link / QR code.
// - The Abratel account never shows nor lets edit its details (server, user, password); a manual one does.
// - Push notifications (our Firebase gateway) and the company contacts are only for the Abratel account.
// An account is manual only when it was explicitly marked here when created: anything else (including whatever
// the activation link brings) is treated as the Abratel account, so nothing is ever shown by mistake.
// The mark lives in the app configuration, under the SHA-256 of the SIP identity (sip:user@domain).
object AbratelManualAccounts {
    private const val CONFIG_SECTION = "abratel_manual_accounts"

    @WorkerThread
    fun mark(core: Core, identity: Address) {
        core.config.setBool(CONFIG_SECTION, key(identity), true)
    }

    @WorkerThread
    fun unmark(core: Core, identity: Address?) {
        if (identity == null) return
        core.config.cleanEntry(CONFIG_SECTION, key(identity))
    }

    @WorkerThread
    fun isManual(core: Core, account: Account?): Boolean {
        val identity = account?.params?.identityAddress ?: return false
        return core.config.getBool(CONFIG_SECTION, key(identity), false)
    }

    // The Abratel extension: the default account when it isn't a manual one, the first non manual account otherwise
    @WorkerThread
    fun abratelAccount(core: Core): Account? {
        val default = core.defaultAccount
        if (default != null && !isManual(core, default)) return default
        return core.accountList.firstOrNull { !isManual(core, it) }
    }

    private fun key(identity: Address): String {
        val uri = "sip:${identity.username.orEmpty()}@${identity.domain.orEmpty()}".lowercase()
        val digest = MessageDigest.getInstance("SHA-256").digest(uri.toByteArray(Charsets.UTF_8))
        return "a" + digest.joinToString("") { "%02x".format(it) }.take(40)
    }
}
