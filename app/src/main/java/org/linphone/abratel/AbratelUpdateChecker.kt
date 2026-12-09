package org.linphone.abratel

import android.content.Context
import android.content.Intent
import androidx.annotation.UiThread
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.edit
import androidx.core.net.toUri
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import com.google.android.material.dialog.MaterialAlertDialogBuilder
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import org.json.JSONObject
import org.linphone.BuildConfig
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.R
import org.linphone.core.tools.Log

// Abratel: "new version available" notice. The app isn't in any store, so the portal publishes
// {"versionCode": <int>, "versionName": "<text>", "url": "<apk download url>", "obrigatoria": false}
// and the app compares versionCode with its own (see the version scheme in app/build.gradle.kts).
// Asked at most once a day and never during a call; any network/format error is silently ignored.
object AbratelUpdateChecker {
    private const val TAG = "[Abratel Update Checker]"

    private const val VERSION_URL = "https://portal.abratel.com.br/app/softphone-versao.json"
    private const val TIMEOUT_MS = 5000
    private const val PREFS = "abratel"
    private const val KEY_LAST_CHECK = "update_last_check"
    private const val KEY_SNOOZE_UNTIL = "update_snooze_until"
    private const val ONE_DAY_MS = 24L * 60 * 60 * 1000
    private const val SNOOZE_MS = 3 * ONE_DAY_MS

    // One attempt per app start (process), set back to false when the attempt couldn't be completed
    private val attempted = AtomicBoolean(false)

    @UiThread
    fun checkOnStart(activity: AppCompatActivity) {
        if (!attempted.compareAndSet(false, true)) return

        val prefs = activity.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val lastCheck = prefs.getLong(KEY_LAST_CHECK, 0L)
        if (lastCheck <= now && now - lastCheck < ONE_DAY_MS) return

        coreContext.postOnCoreThread { core ->
            if (core.callsNb > 0) {
                attempted.set(false) // Try again the next time the main screen is displayed
                return@postOnCoreThread
            }

            activity.lifecycleScope.launch(Dispatchers.IO) {
                try {
                    val response = AbratelHttp.request(VERSION_URL, null, TIMEOUT_MS)
                    if (response.code != 200) {
                        attempted.set(false)
                        return@launch
                    }
                    val json = JSONObject(response.body)
                    val versionCode = json.getInt("versionCode")
                    val versionName = json.optString("versionName", "")
                    val url = json.optString("url", "")
                    val mandatory = json.optBoolean("obrigatoria", false)
                    prefs.edit { putLong(KEY_LAST_CHECK, System.currentTimeMillis()) }

                    if (versionCode <= BuildConfig.VERSION_CODE) return@launch
                    if (!url.startsWith("https://")) return@launch
                    // "Later" silences the notice for 3 days, unless the portal says the update is mandatory
                    val snoozeUntil = prefs.getLong(KEY_SNOOZE_UNTIL, 0L)
                    if (!mandatory && System.currentTimeMillis() < snoozeUntil) return@launch

                    Log.i("$TAG Version [$versionName] ($versionCode) is available, installed one is (${BuildConfig.VERSION_CODE})")
                    coreContext.postOnCoreThread { c ->
                        if (c.callsNb > 0) {
                            // Not during a call: forget this check so it is done again on next app start
                            prefs.edit { remove(KEY_LAST_CHECK) }
                            return@postOnCoreThread
                        }
                        coreContext.postOnMainThread {
                            showDialog(activity, versionName, url)
                        }
                    }
                } catch (e: Exception) {
                    // No network, portal unreachable, unexpected answer...: nothing to show
                    attempted.set(false)
                }
            }
        }
    }

    @UiThread
    private fun showDialog(activity: AppCompatActivity, versionName: String, url: String) {
        if (activity.isFinishing || activity.isDestroyed) return
        if (!activity.lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) return

        val prefs = activity.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val builder = MaterialAlertDialogBuilder(activity)
            .setTitle(R.string.abratel_update_title)
            .setNegativeButton(R.string.abratel_update_later) { _, _ ->
                prefs.edit { putLong(KEY_SNOOZE_UNTIL, System.currentTimeMillis() + SNOOZE_MS) }
            }
            .setPositiveButton(R.string.abratel_update_now) { _, _ ->
                try {
                    activity.startActivity(Intent(Intent.ACTION_VIEW, url.toUri()))
                } catch (e: Exception) {
                    Log.e("$TAG Can't open the download URL in the browser: $e")
                }
            }
        if (versionName.isNotEmpty()) {
            builder.setMessage(activity.getString(R.string.abratel_update_message, versionName))
        }
        builder.show()
    }
}
