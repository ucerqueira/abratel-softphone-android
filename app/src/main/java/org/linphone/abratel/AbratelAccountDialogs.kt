package org.linphone.abratel

import android.text.InputType
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.fragment.app.FragmentActivity
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.R
import org.linphone.core.Account
import org.linphone.core.Core
import org.linphone.core.tools.Log
import org.linphone.ui.main.model.AccountModel

// Abratel 66: tapping an account in the side menu opens this dialog: the name shown in the app (side menu, top bar,
// calls) can be changed, and the account can be deleted (with confirmation). Only accounts of the Abratel activation
// (link / QR code) are added since 66, so this is the only account management left on the phone.
object AbratelAccountDialogs {
    private const val TAG = "[Abratel Account Dialogs]"
    private const val MAX_NAME_LENGTH = 40

    @UiThread
    fun showRename(activity: FragmentActivity, model: AccountModel) {
        if (activity.isFinishing || activity.supportFragmentManager.isStateSaved) return
        val builder = MaterialAlertDialogBuilder(activity)
        val input = EditText(builder.context)
        input.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_WORDS
        input.isSingleLine = true
        input.filters = arrayOf(android.text.InputFilter.LengthFilter(MAX_NAME_LENGTH))
        input.hint = activity.getString(R.string.abratel_account_rename_hint)
        input.setText(model.displayName.value.orEmpty())
        input.setSelection(input.text?.length ?: 0)
        input.id = R.id.abratel_account_rename_input
        val density = activity.resources.displayMetrics.density
        val frame = LinearLayout(builder.context)
        frame.orientation = LinearLayout.VERTICAL
        val padding = (24 * density).toInt()
        frame.setPadding(padding, (8 * density).toInt(), padding, 0)
        frame.addView(input)
        // "Excluir conta" inside the dialog (three dialog buttons would be stacked on a phone)
        val deleteButton = TextView(builder.context)
        deleteButton.text = activity.getString(R.string.abratel_account_delete)
        deleteButton.textSize = 14f
        deleteButton.setTextColor(ContextCompat.getColor(activity, R.color.red_danger_500))
        deleteButton.setPadding(0, (16 * density).toInt(), 0, (8 * density).toInt())
        deleteButton.isClickable = true
        deleteButton.isFocusable = true
        frame.addView(deleteButton)

        val number = AbratelPortal.extensionFromUsername(model.account.params.identityAddress?.username)
        val dialog = builder
            .setTitle(R.string.abratel_account_rename_title)
            .setView(frame)
            .setNegativeButton(R.string.abratel_support_cancel, null)
            .setPositiveButton(R.string.abratel_account_rename_save) { _, _ ->
                val name = input.text?.toString().orEmpty().trim()
                coreContext.postOnCoreThread { core -> rename(core, model, name) }
            }
            .show()
        deleteButton.setOnClickListener {
            dialog.dismiss()
            confirmDelete(activity, model, model.displayName.value.orEmpty().ifEmpty { number })
        }
    }

    @UiThread
    private fun confirmDelete(activity: FragmentActivity, model: AccountModel, label: String) {
        if (activity.isFinishing) return
        MaterialAlertDialogBuilder(activity)
            .setTitle(activity.getString(R.string.abratel_account_delete_title, label))
            .setMessage(R.string.abratel_account_delete_message)
            .setNegativeButton(R.string.abratel_support_cancel, null)
            .setPositiveButton(R.string.abratel_account_delete_confirm) { _, _ ->
                coreContext.postOnCoreThread { core -> delete(core, model.account) }
            }
            .show()
    }

    @WorkerThread
    private fun rename(core: Core, model: AccountModel, name: String) {
        val account = model.account
        val params = account.params
        val address = params.identityAddress?.clone() ?: return
        if (address.displayName.orEmpty() == name) return
        address.displayName = name
        val copy = params.clone()
        copy.identityAddress = address
        account.params = copy
        Log.i("$TAG Account name changed")
        model.abratelRefresh()
        if (params.isRegisterEnabled) account.refreshRegister()
    }

    @WorkerThread
    private fun delete(core: Core, account: Account) {
        Log.w("$TAG Removing account [${account.params.identityAddress?.username}] (asked by the user)")
        core.removeAccountWithData(account)
        if (core.accountList.isEmpty()) {
            // The activation is gone with its last account: its support key and company contacts too
            core.config.cleanEntry("ui", "abratel_contacts_url")
            core.config.cleanEntry("abratel", "suporte_chave")
            if (!core.provisioningUri.isNullOrEmpty()) core.provisioningUri = null
            AbratelCompanyContacts.refreshOnCoreThread(core, 0L)
        }
    }
}
