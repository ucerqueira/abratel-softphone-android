package org.linphone.abratel

import android.os.SystemClock
import androidx.annotation.AnyThread
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.lifecycle.MutableLiveData
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.R
import org.linphone.core.Call
import org.linphone.core.Core
import org.linphone.core.tools.Log
import org.linphone.utils.AppUtils
import org.linphone.utils.Event
import org.linphone.utils.LinphoneUtils

// Abratel 68: "Conferência" button of the call screen.
// The button opens the dial pad / contacts (the same screen of "New call"). When the number is sent the call in
// course goes on hold (as with any second call) and the app dials. Then, by itself:
// - the second party ANSWERS -> the calls are merged into a conference hosted by the app (the same merge of the
//   calls list); when the first call was already a conference, the new call joins it;
// - the second party does not answer, is busy, refuses, or the user gives up -> the first call (or the conference)
//   is taken back from hold.
// The manual controls (calls list > merge, transfer) are untouched.
object AbratelAutoConference {
    private const val TAG = "[Abratel Auto Conference]"
    private const val LOGCAT_TAG = "AbratelSoftphone"
    private const val ARMED_FOR_MS = 120000L

    // Pair(text, true = good news): shown by the call screen
    val toastEvent: MutableLiveData<Event<Pair<String, Boolean>>> by lazy { MutableLiveData() }

    @Volatile private var armedAt = 0L
    private var first: Call? = null
    private var second: Call? = null
    private var merged = false
    private var resumeWhenPaused: Call? = null

    // The Conference button was tapped: the next call dialed from the call screen is the one to add
    @UiThread
    fun arm() {
        armedAt = SystemClock.elapsedRealtime()
        log("armed (waiting for the number)")
    }

    // The dial screen was closed: if no number was sent, forget it
    @AnyThread
    fun disarmIfNothingDialed() {
        coreContext.postOnCoreThreadDelayed({
            if (second == null && armedAt != 0L) {
                armedAt = 0L
                log("disarmed (no number sent)")
            }
        }, 1500)
    }

    private fun log(text: String) {
        android.util.Log.i(LOGCAT_TAG, "auto conference: $text")
        Log.i("$TAG $text")
    }

    private fun ended(state: Call.State?): Boolean {
        return state == Call.State.End || state == Call.State.Released || state == Call.State.Error
    }

    private fun name(call: Call): String {
        val address = call.remoteAddress
        val contact = coreContext.contactsManager.findContactByAddress(address)
        return contact?.name ?: LinphoneUtils.getDisplayName(address)
    }

    // Called by the Core listener of CoreContext for every call state
    @WorkerThread
    fun onCallStateChanged(core: Core, call: Call, state: Call.State?) {
        val pausedToResume = resumeWhenPaused
        if (pausedToResume != null && call == pausedToResume) {
            if (state == Call.State.Paused) {
                resumeWhenPaused = null
                log("first call is now on hold, taking it back")
                pausedToResume.resume()
            } else if (ended(state) || state == Call.State.StreamsRunning) {
                resumeWhenPaused = null
            }
        }

        val armed = armedAt != 0L && SystemClock.elapsedRealtime() - armedAt < ARMED_FOR_MS
        if (armed && second == null && call.dir == Call.Dir.Outgoing &&
            (state == Call.State.OutgoingInit || state == Call.State.OutgoingProgress)
        ) {
            armedAt = 0L
            val others = core.calls.filter { it != call && !ended(it.state) }
            if (others.isEmpty()) {
                log("no other call, this is an ordinary call")
                return
            }
            first = others.firstOrNull { it.conference != null } ?: others.first()
            second = call
            merged = false
            log("dialing the second party, [${others.size}] call(s) waiting on hold")
            return
        }

        val newCall = second ?: return
        if (call == newCall) {
            when (state) {
                Call.State.StreamsRunning -> if (!merged) {
                    merged = true
                    merge(core, newCall)
                }
                Call.State.End, Call.State.Released, Call.State.Error -> {
                    val wasMerged = merged
                    val firstCall = first
                    val who = name(newCall)
                    reset()
                    if (!wasMerged && firstCall != null && !ended(firstCall.state)) {
                        log("second party not reached (${state}), back to the first call")
                        backTo(core, firstCall)
                        toastEvent.postValue(
                            Event(Pair(AppUtils.getFormattedString(R.string.abratel_conference_not_answered, who), false))
                        )
                    }
                }
                else -> {}
            }
        } else if (call == first && ended(state) && !merged) {
            // The first party hung up while the second was ringing: nothing to merge any more
            log("first call ended before the second party answered")
            reset()
        }
    }

    private fun reset() {
        first = null
        second = null
        merged = false
    }

    @WorkerThread
    private fun merge(core: Core, newCall: Call) {
        try {
            val existing = core.calls.firstOrNull { it.conference != null && it != newCall }?.conference
            if (existing != null) {
                log("second party answered, adding it to the conference")
                existing.addParticipant(newCall)
                if (!existing.isIn) existing.enter()
            } else {
                val calls = core.calls.filter { !ended(it.state) }.toTypedArray()
                log("second party answered, merging [${calls.size}] calls into a conference")
                val conference = LinphoneUtils.createGroupCall(
                    LinphoneUtils.getDefaultAccount(),
                    AppUtils.getString(R.string.conference_locally_hosted_title)
                )
                if (conference == null) {
                    log("conference not created")
                    toastEvent.postValue(
                        Event(Pair(AppUtils.getString(R.string.conference_failed_to_merge_calls_into_conference_toast), false))
                    )
                    reset()
                    return
                }
                conference.addParticipants(calls)
            }
            toastEvent.postValue(Event(Pair(AppUtils.getString(R.string.abratel_conference_merged), true)))
        } catch (e: Exception) {
            Log.e("$TAG Merge failed: $e")
        }
        // Done: from here on they are ordinary calls of a conference (and the button can be used again)
        reset()
    }

    @WorkerThread
    private fun backTo(core: Core, firstCall: Call) {
        val conference = firstCall.conference
        if (conference != null) {
            if (!conference.isIn) conference.enter()
            return
        }
        when (firstCall.state) {
            Call.State.Paused -> firstCall.resume()
            Call.State.Pausing -> resumeWhenPaused = firstCall
            else -> log("first call is in state [${firstCall.state}], nothing to take back")
        }
    }
}
