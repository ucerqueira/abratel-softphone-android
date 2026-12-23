package org.linphone.abratel

import android.app.Dialog
import android.content.Context
import android.content.DialogInterface
import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.widget.EditText
import android.widget.TextView
import androidx.annotation.UiThread
import androidx.core.widget.doAfterTextChanged
import androidx.fragment.app.DialogFragment
import androidx.fragment.app.FragmentManager
import androidx.lifecycle.ViewModelProvider
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import com.google.android.material.textfield.TextInputLayout
import org.linphone.R
import org.linphone.abratel.AbratelSupportViewModel.State

// Abratel: "Suporte" dialog (side menu), see AbratelSupportViewModel.
// What was typed is kept when sending fails (and on rotation, by the dialog saved state).
@UiThread
class AbratelSupportDialogFragment : DialogFragment() {
    companion object {
        const val TAG = "AbratelSupportDialog"

        private const val PREFS = "abratel"
        private const val KEY_NAME = "support_name"
        private const val KEY_EMAIL = "support_email"
        private const val KEY_PHONE = "support_phone"

        private val EMAIL_REGEX = Regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]{2,}$")

        @androidx.annotation.AnyThread
        fun isValidEmail(value: String): Boolean = EMAIL_REGEX.matches(value.trim())

        @UiThread
        fun show(fragmentManager: FragmentManager) {
            if (fragmentManager.isStateSaved || fragmentManager.findFragmentByTag(TAG) != null) return
            AbratelSupportDialogFragment().show(fragmentManager, TAG)
        }
    }

    private lateinit var viewModel: AbratelSupportViewModel

    override fun onCreateDialog(savedInstanceState: Bundle?): Dialog {
        viewModel = ViewModelProvider(this)[AbratelSupportViewModel::class.java]

        val builder = MaterialAlertDialogBuilder(requireContext())
        val view = LayoutInflater.from(builder.context).inflate(R.layout.abratel_support_dialog, null)
        val extension = view.findViewById<TextView>(R.id.abratel_support_extension)
        val noKey = view.findViewById<View>(R.id.abratel_support_no_key)
        val form = view.findViewById<View>(R.id.abratel_support_form)
        val subject = view.findViewById<EditText>(R.id.abratel_support_subject)
        val inputLayout = view.findViewById<TextInputLayout>(R.id.abratel_support_message_layout)
        val input = view.findViewById<EditText>(R.id.abratel_support_message)
        val name = view.findViewById<EditText>(R.id.abratel_support_name)
        val nameLayout = view.findViewById<TextInputLayout>(R.id.abratel_support_name_layout)
        val email = view.findViewById<EditText>(R.id.abratel_support_email)
        val emailLayout = view.findViewById<TextInputLayout>(R.id.abratel_support_email_layout)
        val phone = view.findViewById<EditText>(R.id.abratel_support_phone)
        // Abratel 66: the last name / e-mail / phone are remembered (only filled when the field is still empty,
        // the dialog saved state wins on rotation)
        val prefs = requireContext().getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (savedInstanceState == null) {
            name.setText(prefs.getString(KEY_NAME, "").orEmpty())
            email.setText(prefs.getString(KEY_EMAIL, "").orEmpty())
            phone.setText(prefs.getString(KEY_PHONE, "").orEmpty())
        }
        name.doAfterTextChanged { nameLayout.error = null }
        email.doAfterTextChanged { emailLayout.error = null }
        // Abratel 68: centred "sending" notice in place of the form, and the optional log (off by default)
        val sendingView = view.findViewById<View>(R.id.abratel_support_sending)
        sendingView.findViewById<TextView>(R.id.abratel_wait_title).setText(R.string.abratel_support_sending_title)
        sendingView.findViewById<TextView>(R.id.abratel_wait_subtitle).setText(R.string.abratel_support_sending_subtitle)
        val sendLog = view.findViewById<android.widget.CheckBox>(R.id.abratel_support_send_log)
        val scroll = view as? androidx.core.widget.NestedScrollView
        val status = view.findViewById<TextView>(R.id.abratel_support_status)
        val error = view.findViewById<TextView>(R.id.abratel_support_error)
        inputLayout.counterMaxLength = AbratelSupportViewModel.MESSAGE_MAX_LENGTH

        view.findViewById<View>(R.id.abratel_support_resend_config).setOnClickListener {
            AbratelResendConfig.request(requireActivity())
        }

        view.findViewById<View>(R.id.abratel_support_new_activation).setOnClickListener {
            AbratelPortal.open(requireActivity(), viewModel.activationUrl.value ?: AbratelPortal.PORTAL_URL)
        }

        val dialog = builder
            .setTitle(R.string.abratel_support_title)
            .setView(view)
            // Listeners are set in onShow: the Send button must not close the dialog
            .setNegativeButton(R.string.abratel_support_cancel, null)
            .setPositiveButton(R.string.abratel_support_send, null)
            .create()
        dialog.setCanceledOnTouchOutside(false)

        var wired = false
        dialog.setOnShowListener {
            // Called every time the dialog is displayed again (app back from background), wire it only once
            if (wired) return@setOnShowListener
            wired = true

            val send = dialog.getButton(DialogInterface.BUTTON_POSITIVE)
            val cancel = dialog.getButton(DialogInterface.BUTTON_NEGATIVE)

            fun render() {
                val state = viewModel.state.value ?: State.Editing
                val sending = state is State.Sending
                val done = state is State.Done
                val withoutKey = viewModel.hasKey.value == false
                val length = input.text?.toString().orEmpty().trim().length

                // A ticket being sent can't be cancelled, wait for the answer (30 s at most)
                isCancelable = !sending
                cancel.isEnabled = !sending
                cancel.setText(if (done || withoutKey) R.string.abratel_support_close else R.string.abratel_support_cancel)
                send.visibility = if (done || withoutKey) View.GONE else View.VISIBLE
                send.isEnabled = !sending && viewModel.hasKey.value == true &&
                    length >= AbratelSupportViewModel.MESSAGE_MIN_LENGTH &&
                    length <= AbratelSupportViewModel.MESSAGE_MAX_LENGTH
                for (field in arrayOf(subject, input, name, email, phone)) field.isEnabled = !sending
                // Key refused by the portal (the phone was activated again elsewhere): same way out
                val keyRefused = state is State.Failed && state.message?.contains("ativad", ignoreCase = true) == true
                noKey.visibility = if ((withoutKey || keyRefused) && !done) View.VISIBLE else View.GONE
                form.visibility = if (done || withoutKey || sending) View.GONE else View.VISIBLE
                sendLog.isEnabled = !sending
                extension.visibility = if (done || extension.text.isNullOrEmpty()) View.GONE else View.VISIBLE
                sendingView.visibility = if (sending) View.VISIBLE else View.GONE
                if (sending) {
                    // Used by the emulator test (a screen with a spinning indicator can't be dumped)
                    android.util.Log.i(
                        "AbratelSoftphone",
                        "support sending notice [shown] send enabled [${send.isEnabled}] form visible [${form.visibility == View.VISIBLE}]"
                    )
                }
                // The notice, the ticket number and the error are at the top: never below the fold
                if (sending || done || state is State.Failed) scroll?.post { scroll.scrollTo(0, 0) }

                if (state is State.Done) {
                    status.text = getString(R.string.abratel_support_done, state.ticketNumber)
                }
                status.visibility = if (done) View.VISIBLE else View.GONE
                if (state is State.Failed) {
                    error.text = state.message ?: getString(R.string.abratel_support_error)
                }
                error.visibility = if (state is State.Failed) View.VISIBLE else View.GONE
            }

            send.setOnClickListener {
                // Abratel 66: name and e-mail are mandatory (the portal requires them from the app 65 on)
                val typedName = name.text?.toString().orEmpty().trim()
                val typedEmail = email.text?.toString().orEmpty().trim()
                val typedPhone = phone.text?.toString().orEmpty().trim()
                var ok = true
                if (typedName.isEmpty()) {
                    nameLayout.error = getString(R.string.abratel_support_name_required)
                    ok = false
                }
                if (!isValidEmail(typedEmail)) {
                    emailLayout.error = getString(R.string.abratel_support_email_invalid)
                    ok = false
                }
                if (!ok) {
                    (if (typedName.isEmpty()) name else email).requestFocus()
                    return@setOnClickListener
                }
                send.isEnabled = false
                prefs.edit()
                    .putString(KEY_NAME, typedName)
                    .putString(KEY_EMAIL, typedEmail)
                    .putString(KEY_PHONE, typedPhone)
                    .apply()
                viewModel.send(
                    subject.text?.toString().orEmpty(),
                    input.text?.toString().orEmpty(),
                    typedName,
                    typedEmail,
                    typedPhone,
                    sendLog.isChecked
                )
            }
            input.doAfterTextChanged { render() }
            viewModel.extension.observe(this) { number ->
                extension.text = if (number.isNullOrEmpty()) "" else getString(R.string.abratel_support_extension, number)
                render()
            }
            viewModel.hasKey.observe(this) { render() }
            viewModel.state.observe(this) { render() }
            render()
        }

        return dialog
    }
}
