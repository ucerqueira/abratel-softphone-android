package org.linphone.abratel

import android.app.Dialog
import android.content.DialogInterface
import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.widget.CheckBox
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
        val phone = view.findViewById<EditText>(R.id.abratel_support_phone)
        val sendConfig = view.findViewById<CheckBox>(R.id.abratel_support_send_config)
        val progress = view.findViewById<View>(R.id.abratel_support_progress)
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
                for (field in arrayOf(subject, input, name, phone, sendConfig)) field.isEnabled = !sending
                // Key refused by the portal (the phone was activated again elsewhere): same way out
                val keyRefused = state is State.Failed && state.message?.contains("ativad", ignoreCase = true) == true
                noKey.visibility = if ((withoutKey || keyRefused) && !done) View.VISIBLE else View.GONE
                form.visibility = if (done || withoutKey) View.GONE else View.VISIBLE
                extension.visibility = if (done || extension.text.isNullOrEmpty()) View.GONE else View.VISIBLE
                progress.visibility = if (sending) View.VISIBLE else View.GONE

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
                viewModel.send(
                    subject.text?.toString().orEmpty(),
                    input.text?.toString().orEmpty(),
                    name.text?.toString().orEmpty(),
                    phone.text?.toString().orEmpty(),
                    sendConfig.isChecked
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
