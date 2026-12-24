/*
 * Abratel: "Dial" tab, a top-level screen with only the number being typed and the numpad
 * (no history, no suggestions, no contacts). It is the screen the app opens on.
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */
package org.linphone.ui.main.dialer

import android.os.Bundle
import android.text.InputType
import android.view.inputmethod.InputMethodManager
import android.widget.PopupMenu
import androidx.activity.OnBackPressedCallback
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import androidx.annotation.UiThread
import androidx.core.view.doOnLayout
import androidx.core.widget.doAfterTextChanged
import androidx.lifecycle.ViewModelProvider
import org.linphone.R
import org.linphone.databinding.AbratelDialerFragmentBinding
import org.linphone.ui.main.fragment.AbstractMainFragment
import org.linphone.ui.main.history.fragment.StartCallFragment
import org.linphone.utils.addCharacterAtPosition
import org.linphone.utils.removeCharacterAtPosition

@UiThread
class AbratelDialerFragment : AbstractMainFragment() {
    companion object {
        private const val ABRATEL_DIALER_NUMBER_MAX_SP = 40f
    }

    private lateinit var binding: AbratelDialerFragmentBinding

    private lateinit var dialerViewModel: AbratelDialerViewModel

    // Abratel: letters typed with the system keyboard (contact search by name)
    private var abratelLettersMode = false

    // Abratel: in letters mode "back" returns to the keypad instead of leaving the app
    private val abratelLettersBackCallback = object : OnBackPressedCallback(false) {
        override fun handleOnBackPressed() {
            abratelSetLettersMode(false)
        }
    }

    override fun onDefaultAccountChanged() { }

    override fun onPause() {
        // Abratel: back to the keypad only (the system keyboard never stays open over the Dial tab)
        if (abratelLettersMode) abratelSetLettersMode(false)
        super.onPause()
    }

    private fun abratelSetLettersMode(letters: Boolean) {
        abratelLettersMode = letters
        abratelLettersBackCallback.isEnabled = letters
        val number = binding.numpad.dialedNumber
        val inputMethodManager = requireContext().getSystemService(InputMethodManager::class.java)
        number.inputType = if (letters) {
            InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PERSON_NAME or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
        } else {
            InputType.TYPE_CLASS_PHONE
        }
        number.showSoftInputOnFocus = letters
        // With the system keyboard open the keypad rows are hidden (the number and the matches keep the space);
        // what was typed with the keypad is cleared when switching to letters
        if (letters) number.setText("")
        val column = binding.numpad.abratelDialerKeyboard.parent?.parent as? View
        val rows = column?.parent as? ViewGroup
        if (rows != null) {
            for (i in 0 until rows.childCount) {
                val child = rows.getChildAt(i)
                if (child != column) child.visibility = if (letters) View.GONE else View.VISIBLE
            }
        }
        number.setSelection(number.text?.length ?: 0)
        binding.numpad.abratelDialerKeyboard.setImageResource(if (letters) R.drawable.phone else R.drawable.keyboard)
        binding.numpad.abratelDialerKeyboard.contentDescription = getString(
            if (letters) R.string.abratel_dialer_type_numbers else R.string.abratel_dialer_type_letters
        )
        if (letters) {
            number.requestFocus()
            inputMethodManager?.showSoftInput(number, InputMethodManager.SHOW_IMPLICIT)
        } else {
            inputMethodManager?.hideSoftInputFromWindow(number.windowToken, 0)
        }
    }

    private fun abratelPickMatch(match: org.linphone.abratel.AbratelDialerSearch.Match) {
        if (abratelLettersMode) abratelSetLettersMode(false)
        val number = binding.numpad.dialedNumber
        number.setText(match.number)
        number.setSelection(number.text?.length ?: 0)
    }

    // Abratel 70: small icon before the suggestion: clock = call history, person = contact
    private fun abratelSetMatchIcon(view: android.widget.TextView, fromHistory: Boolean) {
        val size = (18 * resources.displayMetrics.density).toInt()
        val icon = androidx.core.content.ContextCompat.getDrawable(
            requireContext(),
            if (fromHistory) R.drawable.clock else R.drawable.user_circle
        )?.mutate()
        icon?.setTint(view.currentTextColor)
        icon?.setBounds(0, 0, size, size)
        view.compoundDrawablePadding = (6 * resources.displayMetrics.density).toInt()
        view.setCompoundDrawablesRelative(icon, null, null, null)
    }

    override fun onResume() {
        super.onResume()
        // Abratel 70: the call history is read into memory each time the Dial tab shows up
        dialerViewModel.abratelLoadHistory()
    }

    override fun onSlidingPaneClosed() { }

    override fun onCreateView(
        inflater: LayoutInflater,
        container: ViewGroup?,
        savedInstanceState: Bundle?
    ): View {
        binding = AbratelDialerFragmentBinding.inflate(layoutInflater)
        return binding.root
    }

    override fun onViewCreated(view: View, savedInstanceState: Bundle?) {
        super.onViewCreated(view, savedInstanceState)

        dialerViewModel = ViewModelProvider(this)[AbratelDialerViewModel::class.java]

        binding.lifecycleOwner = viewLifecycleOwner
        binding.viewModel = dialerViewModel
        observeToastEvents(dialerViewModel)

        val number = binding.numpad.dialedNumber
        // Only the numpad of the screen types here, the system keyboard never shows up
        number.showSoftInputOnFocus = false

        // The typed number always stays on one line, the text shrinks to fit the field
        // (bigger than in the "new call" screen: on the Dial tab the number is the main thing on screen)
        number.doAfterTextChanged {
            StartCallFragment.abratelFitDialedNumber(number, ABRATEL_DIALER_NUMBER_MAX_SP)
            dialerViewModel.abratelSearch(it?.toString().orEmpty())
        }

        // Abratel: keyboard button = type letters (search contacts by name); again = back to the keypad only
        val keyboardButton = binding.numpad.abratelDialerKeyboard
        requireActivity().onBackPressedDispatcher.addCallback(viewLifecycleOwner, abratelLettersBackCallback)
        keyboardButton.setOnClickListener {
            abratelSetLettersMode(!abratelLettersMode)
        }

        // Abratel: suggestions for what was typed. Abratel 70: the call history first (clock icon), the contacts
        // below; tap = put the number in the field (a list when several)
        val matchView = binding.numpad.abratelDialerMatch
        fun render() {
            val matches = dialerViewModel.abratelMatches.value
            val pending = dialerViewModel.abratelContactsPending.value == true
            when {
                matches == null || (matches.isEmpty() && pending) -> {
                    matchView.visibility = View.GONE
                }
                matches.isEmpty() -> {
                    matchView.text = getString(R.string.abratel_dialer_no_contact_found)
                    matchView.setCompoundDrawablesRelativeWithIntrinsicBounds(0, 0, 0, 0)
                    matchView.contentDescription = null
                    matchView.alpha = 0.6f
                    matchView.visibility = View.VISIBLE
                }
                else -> {
                    val first = matches[0]
                    matchView.text = if (matches.size > 1) {
                        getString(R.string.abratel_dialer_more_matches, first.label, matches.size - 1)
                    } else {
                        first.label
                    }
                    abratelSetMatchIcon(matchView, first.fromHistory)
                    matchView.contentDescription = getString(
                        if (first.fromHistory) R.string.abratel_dialer_match_from_history else R.string.abratel_dialer_match_from_contacts,
                        matchView.text
                    )
                    matchView.alpha = 1f
                    matchView.visibility = View.VISIBLE
                }
            }
        }
        dialerViewModel.abratelMatches.observe(viewLifecycleOwner) { render() }
        dialerViewModel.abratelContactsPending.observe(viewLifecycleOwner) { render() }
        matchView.setOnClickListener {
            val matches = dialerViewModel.abratelMatches.value.orEmpty()
            if (matches.size == 1) {
                abratelPickMatch(matches[0])
            } else if (matches.size > 1) {
                val popup = PopupMenu(requireContext(), matchView)
                val tint = matchView.currentTextColor
                matches.forEachIndexed { index, match ->
                    val item = popup.menu.add(0, index, index, match.label)
                    val icon = androidx.core.content.ContextCompat.getDrawable(
                        requireContext(),
                        if (match.fromHistory) R.drawable.clock else R.drawable.user_circle
                    )?.mutate()
                    icon?.setTint(tint)
                    item.icon = icon
                    item.contentDescription = getString(
                        if (match.fromHistory) R.string.abratel_dialer_match_from_history else R.string.abratel_dialer_match_from_contacts,
                        match.label
                    )
                }
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.Q) popup.setForceShowIcon(true)
                popup.setOnMenuItemClickListener { item ->
                    matches.getOrNull(item.itemId)?.let { abratelPickMatch(it) }
                    true
                }
                popup.show()
            }
        }
        number.doOnLayout { StartCallFragment.abratelFitDialedNumber(number, ABRATEL_DIALER_NUMBER_MAX_SP) }

        dialerViewModel.appendDigitEvent.observe(viewLifecycleOwner) {
            it.consume { digit ->
                number.addCharacterAtPosition(digit)
            }
        }

        dialerViewModel.removeCharacterAtCurrentPositionEvent.observe(viewLifecycleOwner) {
            it.consume {
                number.removeCharacterAtPosition()
            }
        }

        dialerViewModel.setDialedNumberEvent.observe(viewLifecycleOwner) {
            it.consume { lastNumber ->
                number.setText(lastNumber)
                number.setSelection(number.text?.length ?: 0)
            }
        }

        dialerViewModel.clearDialedNumberEvent.observe(viewLifecycleOwner) {
            it.consume {
                number.setText("")
            }
        }

        // AbstractMainFragment related

        dialerViewModel.title.value = getString(R.string.abratel_bottom_navigation_dial_label)
        setViewModel(dialerViewModel)
        abratelInitViews(binding.bottomNavBar, R.id.abratelDialerFragment)
    }
}
