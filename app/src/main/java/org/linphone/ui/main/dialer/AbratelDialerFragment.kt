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

    override fun onDefaultAccountChanged() { }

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
        number.doAfterTextChanged { StartCallFragment.abratelFitDialedNumber(number, ABRATEL_DIALER_NUMBER_MAX_SP) }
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
