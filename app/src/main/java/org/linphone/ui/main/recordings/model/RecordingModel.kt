/*
 * Copyright (c) 2010-2024 Belledonne Communications SARL.
 *
 * This file is part of linphone-android
 * (see https://www.linphone.org).
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <http://www.gnu.org/licenses/>.
 */
package org.linphone.ui.main.recordings.model

import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import java.text.SimpleDateFormat
import java.util.Locale
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.core.Factory
import org.linphone.core.tools.Log
import org.linphone.utils.FileUtils
import org.linphone.utils.LinphoneUtils
import org.linphone.utils.TimestampUtils

class RecordingModel
    @WorkerThread
    constructor(
    val filePath: String,
    val fileName: String,
    isLegacy: Boolean = false
) {
    companion object {
        private const val TAG = "[Recording Model]"
    }

    val sipUri: String

    val displayName: String

    val timestamp: Long

    val month: String

    val dateTime: String

    val formattedDuration: String

    val duration: Int

    init {
        if (isLegacy) {
            val username = fileName.split("_")[0]
            val sipAddress = coreContext.core.interpretUrl(username, false)
            sipUri = sipAddress?.asStringUriOnly() ?: username
            displayName = if (sipAddress != null) {
                val contact = coreContext.contactsManager.findContactByAddress(sipAddress)
                contact?.name ?: LinphoneUtils.getDisplayName(sipAddress)
            } else {
                LinphoneUtils.getDisplayableSipUri(sipUri) // Abratel: display without server
            }

            val parsedDate = fileName.split("_")[1]
            var parsedTimestamp = 0L
            try {
                val date = SimpleDateFormat("dd-MM-yyyy-HH-mm-ss", Locale.getDefault()).parse(
                    parsedDate
                )
                parsedTimestamp = date?.time ?: 0L
            } catch (e: Exception) {
                Log.e("$TAG Failed to parse legacy timestamp [$parsedDate]")
            }
            timestamp = parsedTimestamp
        } else if (fileName.startsWith(LinphoneUtils.RECORDING_FILE_NAME_HEADER) && fileName.contains(LinphoneUtils.RECORDING_FILE_NAME_URI_TIMESTAMP_SEPARATOR) && fileName.contains(".")) { // Abratel 66: other names (dd-mm-aaaa_HHhMM_destino.wav) are not parsed here
            val withoutHeader = fileName.substring(LinphoneUtils.RECORDING_FILE_NAME_HEADER.length)
            val indexOfSeparator = withoutHeader.indexOf(
                LinphoneUtils.RECORDING_FILE_NAME_URI_TIMESTAMP_SEPARATOR
            )
            sipUri = withoutHeader.take(indexOfSeparator)
            // Abratel: recordings made with abratel_hide_server_info=1 only have the number in their name
            val sipAddress = if (sipUri.contains(":")) {
                Factory.instance().createAddress(sipUri)
            } else {
                coreContext.core.interpretUrl(sipUri, false)
            }
            displayName = if (sipAddress != null) {
                val contact = coreContext.contactsManager.findContactByAddress(sipAddress)
                contact?.name ?: LinphoneUtils.getDisplayName(sipAddress)
            } else {
                LinphoneUtils.getDisplayableSipUri(sipUri) // Abratel: display without server
            }

            val parsedTimestamp = withoutHeader.substring(
                indexOfSeparator + LinphoneUtils.RECORDING_FILE_NAME_URI_TIMESTAMP_SEPARATOR.length,
                withoutHeader.lastIndexOf(".")
            )
            Log.i(
                "$TAG Extract SIP URI [$sipUri] and timestamp [$parsedTimestamp] from file [$fileName]"
            )
            timestamp = parsedTimestamp.toLong()
        } else {
            sipUri = ""
            displayName = fileName
            timestamp = 0L
        }

        if (timestamp != 0L) {
            month = TimestampUtils.month(timestamp, timestampInSecs = false)
            val date = TimestampUtils.toString(
                timestamp,
                timestampInSecs = false,
                onlyDate = true,
                shortDate = false
            )
            val time = TimestampUtils.timeToString(timestamp, timestampInSecs = false)
            dateTime = "$date - $time"
        } else {
            month = ""
            dateTime = ""
        }

        // Abratel: a file the player can't open (or with no length) has no duration: "--:--" instead of the
        // "59:59" that formatting -1 gave; the player is always closed again (it was left open before)
        val audioPlayer = coreContext.core.createLocalPlayer(null, null, null)
        var length = 0
        if (audioPlayer != null) {
            try {
                if (audioPlayer.open(filePath) == 0) length = audioPlayer.duration
            } catch (e: Exception) {
                Log.e("$TAG Abratel: can't read recording [$fileName]: $e")
            } finally {
                try {
                    audioPlayer.close()
                } catch (_: Exception) {
                }
            }
        }
        if (length > 0) {
            duration = length
            formattedDuration = SimpleDateFormat("mm:ss", Locale.getDefault()).format(length)
        } else {
            Log.w("$TAG Abratel: recording [$fileName] can't be played (invalid or unfinished file)")
            duration = 0
            formattedDuration = "--:--"
        }
    }

    @UiThread
    suspend fun delete() {
        Log.i("$TAG Deleting call recording [$filePath]")
        FileUtils.deleteFile(filePath)
    }
}
