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
import org.linphone.R
import org.linphone.abratel.AbratelDialerSearch
import org.linphone.core.Call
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

    // Abratel: redial, the last called number is put in the field
    val setDialedNumberEvent: MutableLiveData<Event<String>> by lazy {
        MutableLiveData()
    }

    // Abratel: contacts matching what was typed (T9 digits or letters); null = no search (nothing shown)
    val abratelMatches = MutableLiveData<List<AbratelDialerSearch.Match>?>(null)

    private var abratelSearchSequence = 0

    @UiThread
    fun abratelSearch(query: String) {
        val sequence = ++abratelSearchSequence
        val q = query.trim()
        val byText = q.any { it.isLetter() }
        if (q.isEmpty() || (!byText && q.count { it.isDigit() } < 2)) {
            abratelMatches.value = null
            return
        }
        coreContext.postOnCoreThread { core ->
            val result = AbratelDialerSearch.search(core, q)
            coreContext.postOnMainThread {
                if (sequence == abratelSearchSequence) abratelMatches.value = result
            }
        }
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
                val typed = dialedNumber.value.orEmpty().trim()
                // Abratel: a name typed with letters calls the first contact found
                val byName = typed.any { it.isLetter() }
                val number = if (byName) abratelMatches.value?.firstOrNull()?.number.orEmpty() else typed
                if (byName && number.isEmpty()) {
                    showRedToast(R.string.abratel_dialer_no_contact_found, R.drawable.warning_circle)
                } else if (number.isNotEmpty()) {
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
                } else {
                    // Abratel: redial. With nothing typed, the call button brings back the last number
                    // called; pressing it again places the call
                    coreContext.postOnCoreThread { core ->
                        val last = core.callLogs.firstOrNull { it.dir == Call.Dir.Outgoing }
                        val lastNumber = LinphoneUtils.abratelExtensionOnly(
                            last?.remoteAddress?.username.orEmpty()
                        )
                        if (lastNumber.isNotEmpty()) {
                            Log.i("$TAG Nothing typed, bringing back last called number")
                            setDialedNumberEvent.postValue(Event(lastNumber))
                        } else {
                            Log.i("$TAG Nothing typed and no outgoing call in history")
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
