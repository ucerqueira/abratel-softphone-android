package org.linphone.abratel

import android.content.Context
import android.media.AudioManager
import android.media.ToneGenerator
import androidx.annotation.UiThread
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.LinphoneApplication.Companion.corePreferences
import org.linphone.core.tools.Log

// Abratel: key-press sound (DTMF tone) of the Dial tab keys, setting "Som das teclas" (on by default).
// Played locally by Android (ToneGenerator on the DTMF stream), like the phone's own dialer: silent when the
// phone is in silent / vibrate mode. Never used during a call (the in-call numpad sends real DTMFs).
object AbratelDialTones {
    private const val TAG = "[Abratel Dial Tones]"
    private const val VOLUME = 70 // percent of the DTMF stream volume (68: 30% quieter than the 100 of builds 64 to 67)
    private const val DURATION_MS = 150

    private var generator: ToneGenerator? = null

    @UiThread
    fun play(key: String) {
        if (key.isEmpty() || !corePreferences.abratelDialpadTones) return
        val tone = when (key[0]) {
            '0' -> ToneGenerator.TONE_DTMF_0
            '1' -> ToneGenerator.TONE_DTMF_1
            '2' -> ToneGenerator.TONE_DTMF_2
            '3' -> ToneGenerator.TONE_DTMF_3
            '4' -> ToneGenerator.TONE_DTMF_4
            '5' -> ToneGenerator.TONE_DTMF_5
            '6' -> ToneGenerator.TONE_DTMF_6
            '7' -> ToneGenerator.TONE_DTMF_7
            '8' -> ToneGenerator.TONE_DTMF_8
            '9' -> ToneGenerator.TONE_DTMF_9
            '*' -> ToneGenerator.TONE_DTMF_S
            '#' -> ToneGenerator.TONE_DTMF_P
            else -> return
        }
        try {
            val audioManager = coreContext.context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audioManager != null && audioManager.ringerMode != AudioManager.RINGER_MODE_NORMAL) return
            if (audioManager != null && audioManager.mode == AudioManager.MODE_IN_COMMUNICATION) return
            val tones = generator ?: ToneGenerator(AudioManager.STREAM_DTMF, VOLUME).also { generator = it }
            tones.startTone(tone, DURATION_MS)
        } catch (e: Exception) {
            // ToneGenerator may fail when the audio system is busy: no sound, nothing else
            Log.w("$TAG Can't play key tone: ${e.javaClass.simpleName}")
            release()
        }
    }

    @UiThread
    fun release() {
        try {
            generator?.release()
        } catch (_: Exception) {
        }
        generator = null
    }
}
