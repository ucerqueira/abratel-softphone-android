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

    // Abratel: suggestions for what was typed (T9 digits or letters); null = no search (nothing shown).
    // Abratel 70: the numbers of the call history come first and right away (they are kept in memory); the contact
    // search starts at the same time and its results are added below when it ends, without moving the history lines.
    val abratelMatches = MutableLiveData<List<AbratelDialerSearch.Match>?>(null)

    // The contact search for what is typed has not ended yet ("no contact found" is not shown meanwhile)
    val abratelContactsPending = MutableLiveData(false)

    private var abratelSearchSequence = 0

    @Volatile
    private var abratelHistory: List<AbratelDialerSearch.HistoryEntry> = emptyList()

    private var abratelHistoryLoads = 0

    private var abratelLastQuery = ""

    // Reads the call history into memory (fast), then puts the contacts' names on it (slower, one pass)
    @UiThread
    fun abratelLoadHistory() {
        val load = ++abratelHistoryLoads
        coreContext.postOnCoreThread { core ->
            val started = System.currentTimeMillis()
            val entries = AbratelDialerSearch.history(core)
            coreContext.postOnMainThread {
                if (load == abratelHistoryLoads) {
                    // names already known are kept until the new ones arrive
                    val known = abratelHistory.associate { it.number to it.name }
                    abratelHistory = entries.map { if (it.name.isEmpty()) it.copy(name = known[it.number].orEmpty()) else it }
                    if (abratelLastQuery.isNotEmpty()) abratelSearch(abratelLastQuery)
                }
            }
            val historyMs = System.currentTimeMillis() - started
            val named = AbratelDialerSearch.historyWithNames(core, entries)
            android.util.Log.i(
                "AbratelSoftphone",
                "dialer history: numbers [${entries.size}] read in [$historyMs] ms, names [${named.count { it.name.isNotEmpty() }}] in [${System.currentTimeMillis() - started}] ms"
            )
            coreContext.postOnMainThread {
                if (load == abratelHistoryLoads) abratelHistory = named
            }
        }
    }

    @UiThread
    fun abratelSearch(query: String) {
        val sequence = ++abratelSearchSequence
        val q = query.trim()
        abratelLastQuery = q
        val byText = q.any { it.isLetter() }
        if (q.isEmpty()) {
            abratelContactsPending.value = false
            abratelMatches.value = null
            return
        }
        // 1) history: in memory, shown now
        val started = System.currentTimeMillis()
        val fromHistory = AbratelDialerSearch.searchHistory(abratelHistory, q)
        // 2) contacts: from the second digit on (one digit would match almost every name the T9 way)
        val searchContacts = byText || q.count { it.isDigit() } >= 2
        abratelContactsPending.value = searchContacts
        abratelMatches.value = if (fromHistory.isEmpty() && !searchContacts) null else fromHistory
        android.util.Log.i(
            "AbratelSoftphone",
            "dialer suggestions: stage [history] typed [${q.length}] history [${fromHistory.size}] contacts pending [$searchContacts]"
        )
        if (!searchContacts) return
        coreContext.postOnCoreThread { core ->
            val result = AbratelDialerSearch.search(core, q)
            coreContext.postOnMainThread {
                if (sequence == abratelSearchSequence) {
                    val merged = AbratelDialerSearch.merge(fromHistory, result)
                    android.util.Log.i(
                        "AbratelSoftphone",
                        "dialer suggestions: stage [contacts] typed [${q.length}] history [${fromHistory.size}] contacts [${result.size}] duplicates removed [${fromHistory.size + result.size - merged.size}] total [${merged.size}] after [${System.currentTimeMillis() - started}] ms"
                    )
                    abratelContactsPending.value = false
                    abratelMatches.value = merged
                }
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
