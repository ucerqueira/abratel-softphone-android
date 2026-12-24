package org.linphone.abratel

import androidx.annotation.WorkerThread
import androidx.lifecycle.MutableLiveData
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.LinphoneApplication.Companion.corePreferences
import org.linphone.core.Call
import org.linphone.core.Conference
import org.linphone.core.Core
import org.linphone.core.tools.Log
import org.linphone.utils.LinphoneUtils

// Abratel 70: recording of the conference hosted by the app (calls merged here).
// The recorder of a call only knows that call, and the engine refuses it once the call is part of a conference
// ("not supported in conference"): until build 69 the Record button lit up in a conference and nothing was recorded.
// The conference has its own recorder, plugged into the mixer where every voice passes (ours and each party's):
// Conference.startRecording(path). This object is the only place that starts / stops it:
// - Record button in the conference screen: starts / stops the recording of the conference;
// - "Record all calls": the conference is recorded as soon as it exists;
// - a call that was being recorded and becomes part of a conference: its file is closed (it holds the part before
//   the conference) and the conference goes on in a file of its own ("..._conferencia.wav"), all voices in it;
// - the conference ends and a call stays: that call goes on being recorded in its own file;
// - Record tapped to stop: nothing is restarted by itself until the calls end.
object AbratelConferenceRecorder {
    private const val TAG = "[Abratel Conference Recorder]"
    private const val LOGCAT_TAG = "AbratelSoftphone"
    const val FILE_LABEL = "conferencia"

    // What the call screen shows while in a conference (red dot, Record button selected)
    val recording = MutableLiveData(false)

    private var stoppedByUser = false
    private var continueOnCalls = false
    private var startPending = false

    private fun log(text: String) {
        android.util.Log.i(LOGCAT_TAG, "conference recording: $text")
        Log.i("$TAG $text")
    }

    @WorkerThread
    fun isRecording(conference: Conference?): Boolean {
        return try {
            conference?.isRecording == true
        } catch (e: Exception) {
            false
        }
    }

    @WorkerThread
    private fun start(conference: Conference, reason: String): Boolean {
        if (isRecording(conference)) {
            recording.postValue(true)
            return true
        }
        val path = LinphoneUtils.abratelRecordingFilePath(FILE_LABEL)
        val result = try {
            conference.startRecording(path)
        } catch (e: Exception) {
            Log.e("$TAG startRecording failed: $e")
            -1
        }
        val ok = result == 0 && isRecording(conference)
        // (never the folder in the ordinary log; the emulator test reads the path from logcat)
        android.util.Log.i(
            LOGCAT_TAG,
            "conference recording [$ok] reason [$reason] calls [${conference.core.callsNb}] file [${path.substringAfterLast('/')}] path [$path]"
        )
        Log.i("$TAG Recording [$ok] ($reason) into [${path.substringAfterLast('/')}]")
        recording.postValue(ok)
        return ok
    }

    @WorkerThread
    private fun stop(conference: Conference, reason: String) {
        if (isRecording(conference)) {
            try {
                conference.stopRecording()
            } catch (e: Exception) {
                Log.e("$TAG stopRecording failed: $e")
            }
            android.util.Log.i(LOGCAT_TAG, "conference recording [false] reason [$reason]")
            Log.i("$TAG Recording stopped ($reason)")
        }
        recording.postValue(false)
    }

    // Record button of the conference screen. Returns the new state.
    @WorkerThread
    fun toggle(conference: Conference): Boolean {
        return if (isRecording(conference)) {
            stoppedByUser = true
            continueOnCalls = false
            stop(conference, "button")
            false
        } else {
            stoppedByUser = false
            start(conference, "button")
        }
    }

    // A call of the conference is running (it has just been merged, or came back from hold)
    @WorkerThread
    fun onCallRunningInConference(call: Call) {
        val conference = call.conference ?: return
        var wanted = corePreferences.automaticallyStartCallRecording && !corePreferences.disableCallRecordings
        if (call.params.isRecording) {
            // The recorder of the call stopped writing when the call entered the conference: close its file
            log("call was being recorded before the conference, closing its file")
            try {
                call.stopRecording()
            } catch (e: Exception) {
                Log.e("$TAG stopRecording of the call failed: $e")
            }
            wanted = true
        }
        if (!wanted || stoppedByUser || isRecording(conference) || startPending) {
            if (isRecording(conference)) recording.postValue(true)
            return
        }
        // A moment later: the calls being merged are all in by then (one start for the whole merge)
        startPending = true
        coreContext.postOnCoreThreadDelayed({
            startPending = false
            val current = coreContext.core.calls.firstOrNull { it.conference != null }?.conference
            if (current != null && !stoppedByUser) start(current, "automatic")
        }, 400)
    }

    // The conference is ending: close the file; the call that stays goes on being recorded
    @WorkerThread
    fun onConferenceStateChanged(conference: Conference, state: Conference.State?) {
        if (state == Conference.State.TerminationPending || state == Conference.State.Terminated || state == Conference.State.Deleted) {
            if (isRecording(conference)) {
                continueOnCalls = true
                stop(conference, "conference ended")
            } else {
                recording.postValue(false)
            }
        }
    }

    // A call is running outside of any conference: the one left when a recorded conference ended keeps being recorded
    @WorkerThread
    fun onCallRunningAlone(core: Core, call: Call) {
        if (!continueOnCalls) return
        if (core.calls.any { it.conference != null }) return
        continueOnCalls = false
        if (stoppedByUser || call.params.isRecording || corePreferences.disableCallRecordings) return
        log("conference ended while being recorded, the call left keeps being recorded")
        call.startRecording()
        android.util.Log.i(
            LOGCAT_TAG,
            "recording [${call.params.isRecording}] after conference file [${call.params.recordFile.orEmpty().substringAfterLast('/')}] path [${call.params.recordFile.orEmpty()}]"
        )
    }

    @WorkerThread
    fun onLastCallEnded() {
        stoppedByUser = false
        continueOnCalls = false
        startPending = false
        recording.postValue(false)
    }
}
