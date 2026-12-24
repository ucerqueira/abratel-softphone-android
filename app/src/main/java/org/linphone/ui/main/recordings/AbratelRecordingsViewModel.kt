/*
 * Abratel 66: "Recordings" tab, the call recordings of this phone (newest first).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */
package org.linphone.ui.main.recordings

import android.media.MediaMetadataRetriever
import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.lifecycle.MutableLiveData
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.abratel.AbratelCompanyContacts
import org.linphone.core.tools.Log
import org.linphone.ui.main.viewmodel.AbstractMainViewModel
import org.linphone.utils.FileUtils

class AbratelRecordingsViewModel
    @UiThread
    constructor() : AbstractMainViewModel() {
    companion object {
        private const val TAG = "[Abratel Recordings ViewModel]"

        // 66 and later (same as the Windows app): "dd-mm-aaaa_HHhMM_<destino>.wav", " (2)" when several in a minute
        private val CURRENT_NAME = Regex("^(\\d\\d)-(\\d\\d)-(\\d{4})_(\\d\\d)h(\\d\\d)_(.*?)(?: \\(\\d+\\))?\\.[A-Za-z0-9]+$")

        // Up to 65: "call_recording_<number or sip uri>_on_<milliseconds>.wav|.mkv"
        private val OLD_NAME = Regex("^call_recording_(.*)_on_(\\d+)\\.[A-Za-z0-9]+$")

        private val EXTENSIONS = setOf("wav", "mkv", "mka", "ogg", "opus", "smff", "m4a", "mp3")

        // A WAV with only its header: the call was not really recorded
        private const val MIN_SIZE = 44L
    }

    class Recording(
        val path: String,
        val fileName: String,
        val timestamp: Long,
        // Contact name or number of the other side ("" when unknown)
        val title: String,
        // "dd/mm/aaaa HH:MM"
        val whenText: String,
        // milliseconds, 0 = can't be read
        val durationMs: Long
    )

    val recordings = MutableLiveData<List<Recording>>()

    init {
        title.value = ""
        refresh()
    }

    @UiThread
    fun refresh() {
        coreContext.postOnCoreThread {
            recordings.postValue(computeList())
        }
    }

    @WorkerThread
    private fun computeList(): List<Recording> {
        val list = arrayListOf<Recording>()
        val folder = FileUtils.getFileStorageDir(isRecording = true)
        for (file in folder.listFiles().orEmpty()) {
            try {
                if (!file.isFile || file.length() <= MIN_SIZE) continue
                if (file.extension.lowercase(Locale.ROOT) !in EXTENSIONS) continue
                list.add(read(file))
            } catch (e: Exception) {
                Log.e("$TAG Can't read recording [${file.name}]: $e")
            }
        }
        list.sortByDescending { it.timestamp }
        Log.i("$TAG [${list.size}] recording(s) in [${folder.name}]")
        return list
    }

    @WorkerThread
    private fun read(file: File): Recording {
        var timestamp = file.lastModified()
        var destination = file.nameWithoutExtension
        val current = CURRENT_NAME.find(file.name)
        val old = OLD_NAME.find(file.name)
        if (current != null) {
            val (day, month, year, hour, minute, dest) = current.destructured
            val calendar = Calendar.getInstance()
            calendar.set(year.toInt(), month.toInt() - 1, day.toInt(), hour.toInt(), minute.toInt(), 0)
            calendar.set(Calendar.MILLISECOND, 0)
            timestamp = calendar.timeInMillis
            destination = dest
        } else if (old != null) {
            destination = old.groupValues[1].removePrefix("sips:").removePrefix("sip:").substringBefore("@")
            timestamp = old.groupValues[2].toLongOrNull() ?: timestamp
        }
        destination = destination.replace('_', '*').trim()
        // Abratel 70: recording of a conference hosted by the app
        if (destination == org.linphone.abratel.AbratelConferenceRecorder.FILE_LABEL) {
            val whenConference = SimpleDateFormat("dd/MM/yyyy HH:mm", Locale.getDefault()).format(Date(timestamp))
            return Recording(
                file.absolutePath, file.name, timestamp,
                org.linphone.utils.AppUtils.getString(org.linphone.R.string.abratel_recordings_conference), whenConference, readDuration(file)
            )
        }
        val whenText = SimpleDateFormat("dd/MM/yyyy HH:mm", Locale.getDefault()).format(Date(timestamp))
        return Recording(file.absolutePath, file.name, timestamp, displayName(destination), whenText, readDuration(file))
    }

    // "Ana Souza · 1001" for a known contact, the number otherwise
    @WorkerThread
    private fun displayName(number: String): String {
        if (number.isEmpty()) return ""
        try {
            val friend = AbratelCompanyContacts.findByExtension(number)
                ?: coreContext.core.interpretUrl(number, false)?.let { coreContext.contactsManager.findContactByAddress(it) }
            val name = friend?.name.orEmpty().trim()
            if (name.isNotEmpty() && name != number) return "$name · $number"
        } catch (e: Exception) {
            Log.w("$TAG Contact lookup failed: ${e.javaClass.simpleName}")
        }
        return number
    }

    @WorkerThread
    private fun readDuration(file: File): Long {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
        } catch (e: Exception) {
            0L
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }

    @UiThread
    fun delete(recording: Recording) {
        coreContext.postOnCoreThread {
            val file = File(recording.path)
            val folder = FileUtils.getFileStorageDir(isRecording = true)
            // Only a file of the recordings folder
            if (file.parentFile?.canonicalPath == folder.canonicalPath && file.delete()) {
                Log.i("$TAG Recording [${recording.fileName}] deleted")
            } else {
                Log.w("$TAG Recording [${recording.fileName}] not deleted")
            }
            recordings.postValue(computeList())
        }
    }
}
