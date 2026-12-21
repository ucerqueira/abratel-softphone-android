package org.linphone.abratel

import android.app.Dialog
import android.os.Bundle
import android.view.LayoutInflater
import android.view.View
import android.widget.TextView
import androidx.annotation.UiThread
import androidx.fragment.app.DialogFragment
import androidx.fragment.app.FragmentManager
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import org.linphone.BuildConfig
import org.linphone.R

// Abratel 66: "Sobre" (side menu). Only the Abratel part: logo, "Abratel Phone 66", build date (UTC) and commit.
// No "based on Linphone", licence text or licence / source code buttons (same as the Windows app 66).
@UiThread
class AbratelAboutDialogFragment : DialogFragment() {
    companion object {
        const val TAG = "AbratelAboutDialog"

        @UiThread
        fun show(fragmentManager: FragmentManager) {
            if (fragmentManager.isStateSaved || fragmentManager.findFragmentByTag(TAG) != null) return
            AbratelAboutDialogFragment().show(fragmentManager, TAG)
        }
    }

    override fun onCreateDialog(savedInstanceState: Bundle?): Dialog {
        val builder = MaterialAlertDialogBuilder(requireContext())
        val view = LayoutInflater.from(builder.context).inflate(R.layout.abratel_about_dialog, null)
        view.findViewById<TextView>(R.id.abratel_about_name).text =
            getString(R.string.abratel_about_version, getString(R.string.app_name), BuildConfig.VERSION_NAME)
        view.findViewById<TextView>(R.id.abratel_about_built).text =
            getString(R.string.abratel_about_built, BuildConfig.ABRATEL_BUILD_DATE)
        val commit = view.findViewById<TextView>(R.id.abratel_about_commit)
        if (BuildConfig.ABRATEL_COMMIT.isNotEmpty()) {
            commit.text = getString(R.string.abratel_about_commit, BuildConfig.ABRATEL_COMMIT)
        } else {
            commit.visibility = View.GONE
        }
        return builder
            .setView(view)
            .setPositiveButton(R.string.abratel_support_close, null)
            .create()
    }
}
