package org.linphone.abratel

import android.os.Environment
import androidx.annotation.AnyThread
import org.linphone.utils.FileUtils

// Abratel: where call recordings are stored, written the way the phone's file manager shows it
// ("Android/data/br.com.abratel.softphone/files/Recordings" in the internal storage).
object AbratelRecordings {
    @AnyThread
    fun folderForDisplay(): String {
        val folder = FileUtils.getFileStorageDir(isRecording = true).absolutePath
        val root = try {
            Environment.getExternalStorageDirectory().absolutePath
        } catch (e: Exception) {
            ""
        }
        return if (root.isNotEmpty() && folder.startsWith("$root/")) folder.removePrefix("$root/") else folder
    }
}
