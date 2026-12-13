package org.linphone.abratel

import androidx.annotation.AnyThread
import androidx.annotation.WorkerThread
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.R
import org.linphone.core.Account
import org.linphone.core.Core
import org.linphone.core.RegistrationState
import org.linphone.core.tools.Log
import org.linphone.utils.AppUtils
import org.linphone.utils.Event

// Abratel: "Reconectar ramal" (side menu and account details): unregisters the accounts and registers them
// again, then tells the result in a toast (green when registered, red otherwise). Accounts whose registration
// was switched off by the user are left alone.
object AbratelReconnect {
    private const val TAG = "[Abratel Reconnect]"
    private const val REGISTER_AGAIN_DELAY_MS = 1500L
    private const val RESULT_TIMEOUT_MS = 15000L
    private const val POLL_MS = 500L

    private var running = false

    @AnyThread
    fun reconnect(onlyAccount: Account? = null) {
        coreContext.postOnCoreThread { core ->
            if (running) return@postOnCoreThread
            val accounts = (if (onlyAccount != null) listOf(onlyAccount) else core.accountList.toList())
                .filter { it.params.isRegisterEnabled }
            if (accounts.isEmpty()) {
                toast(false, AppUtils.getString(R.string.abratel_reconnect_no_account))
                return@postOnCoreThread
            }
            running = true
            Log.i("$TAG Unregistering [${accounts.size}] account(s)")
            for (account in accounts) {
                val params = account.params.clone()
                params.isRegisterEnabled = false
                account.params = params
            }
            coreContext.postOnCoreThreadDelayed({ c ->
                Log.i("$TAG Registering [${accounts.size}] account(s) again")
                for (account in accounts) {
                    val params = account.params.clone()
                    params.isRegisterEnabled = true
                    account.params = params
                }
                c.refreshRegisters()
                waitForResult(c, accounts, System.currentTimeMillis())
            }, REGISTER_AGAIN_DELAY_MS)
        }
    }

    @WorkerThread
    private fun waitForResult(core: Core, accounts: List<Account>, startedAt: Long) {
        val states = accounts.map { it.state }
        val done = states.all { it == RegistrationState.Ok || it == RegistrationState.Failed }
        val timedOut = System.currentTimeMillis() - startedAt >= RESULT_TIMEOUT_MS
        if (!done && !timedOut) {
            coreContext.postOnCoreThreadDelayed({ c -> waitForResult(c, accounts, startedAt) }, POLL_MS)
            return
        }
        running = false
        val ok = states.all { it == RegistrationState.Ok }
        Log.i("$TAG Reconnection finished, states $states")
        val names = accounts.joinToString(", ") {
            AbratelPortal.extensionFromUsername(it.params.identityAddress?.username).ifEmpty { "?" }
        }
        val message = if (ok) {
            AppUtils.getFormattedString(R.string.abratel_reconnect_ok, names)
        } else if (!core.isNetworkReachable) {
            AppUtils.getString(R.string.abratel_reconnect_no_network)
        } else {
            AppUtils.getFormattedString(R.string.abratel_reconnect_failed, names)
        }
        toast(ok, message)
    }

    @AnyThread
    private fun toast(ok: Boolean, message: String) {
        val icon = if (ok) R.drawable.check else R.drawable.warning_circle
        if (ok) {
            coreContext.abratelShowFormattedGreenToastEvent.postValue(Event(Pair(message, icon)))
        } else {
            coreContext.showFormattedRedToastEvent.postValue(Event(Pair(message, icon)))
        }
    }
}
