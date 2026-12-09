/*
 * Abratel: "Dial" tab, a top-level screen with only the number being typed and the numpad
 * (no history, no suggestions, no contacts).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */
package org.linphone.ui.main.dialer

import androidx.annotation.UiThread
import androidx.lifecycle.MutableLiveData
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.core.tools.Log
import org.linphone.ui.main.history.model.NumpadModel
import org.linphone.ui.main.viewmodel.AbstractMainViewModel
import org.linphone.utils.Event
import org.linphone.utils.LinphoneUtils

class AbratelDialerViewModel
    @UiThread
    constructor() : AbstractMainViewModel() {
    companion object {
        private const val TAG = "[Abratel Dialer ViewModel]"
    }

    val dialedNumber = MutableLiveData<String>()

    // Same numpad model (and same way of placing the call) as the upstream StartCallViewModel
    val numpadModel: NumpadModel

    val appendDigitEvent: MutableLiveData<Event<String>> by lazy {
        MutableLiveData()
    }

    val removeCharacterAtCurrentPositionEvent: MutableLiveData<Event<Boolean>> by lazy {
        MutableLiveData()
    }

    val clearDialedNumberEvent: MutableLiveData<Event<Boolean>> by lazy {
        MutableLiveData()
    }

    init {
        dialedNumber.value = ""

        numpadModel = NumpadModel(
            false,
            { digit -> // onDigitClicked
                appendDigitEvent.value = Event(digit)
            },
            { // onVoicemailClicked
                coreContext.postOnCoreThread {
                    val account = LinphoneUtils.getDefaultAccount()
                    val voicemailAddress = account?.params?.voicemailAddress
                    if (voicemailAddress != null) {
                        Log.i("$TAG Calling voicemail")
                        coreContext.startCall(voicemailAddress)
                    } else {
                        Log.w("$TAG No voicemail URI configured for current account, nothing to do")
                    }
                }
            },
            { // onBackspaceClicked
                removeCharacterAtCurrentPositionEvent.value = Event(true)
            },
            { // onCallClicked
                val number = dialedNumber.value.orEmpty().trim()
                if (number.isNotEmpty()) {
                    coreContext.postOnCoreThread { core ->
                        val address = core.interpretUrl(
                            number,
                            LinphoneUtils.applyInternationalPrefix()
                        )
                        if (address != null) {
                            Log.i("$TAG Calling [${address.asStringUriOnly()}]")
                            coreContext.startAudioCall(address)
                            // Field is emptied, ready for the next call
                            clearDialedNumberEvent.postValue(Event(true))
                        } else {
                            Log.e("$TAG Failed to parse [$number] as SIP address")
                        }
                    }
                }
            },
            { // onTransferCallClicked, no transfer from this screen
            },
            { // onClearClicked
                clearDialedNumberEvent.value = Event(true)
            }
        )
    }
}
