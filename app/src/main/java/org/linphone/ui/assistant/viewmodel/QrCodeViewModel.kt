/*
 * Copyright (c) 2010-2023 Belledonne Communications SARL.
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
package org.linphone.ui.assistant.viewmodel

import androidx.annotation.UiThread
import androidx.annotation.WorkerThread
import androidx.lifecycle.MutableLiveData
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.core.ConfiguringState
import org.linphone.core.Core
import org.linphone.core.CoreListenerStub
import org.linphone.core.tools.Log
import org.linphone.ui.GenericViewModel
import org.linphone.utils.Event
import org.linphone.R
import org.linphone.core.GlobalState
import org.linphone.utils.LinphoneUtils

class QrCodeViewModel
    @UiThread
    constructor() : GenericViewModel() {
    companion object {
        private const val TAG = "[Qr Code Scanner ViewModel]"

        // Abratel: do not fetch again right away a link that just failed
        private const val FAILED_URL_COOLDOWN_MS = 10000L
    }

    private var provisioningInProgress = false

    private var provisioningFailed = false

    private var lastUrl = ""

    private var lastFailedUrl = ""

    private var lastFailureTimestamp = 0L

    val remoteProvisioningSuccessfulEvent = MutableLiveData<Event<Boolean>>()

    val onErrorEvent = MutableLiveData<Event<Boolean>>()

    private val coreListener = object : CoreListenerStub() {
        @WorkerThread
        override fun onConfiguringStatus(core: Core, status: ConfiguringState, message: String?) {
            Log.i("$TAG Configuring state is [$status]")
            if (status == ConfiguringState.Failed) {
                Log.e("$TAG Failure applying remote provisioning: $message")
                // Abratel: wait for the Core to be ON again before restarting the scanner
                provisioningFailed = true
            }
        }

        @WorkerThread
        override fun onGlobalStateChanged(core: Core, state: GlobalState?, message: String) {
            if (state == GlobalState.On) {
                if (!provisioningInProgress) return
                provisioningInProgress = false

                if (provisioningFailed || core.accountList.isEmpty()) {
                    // Abratel: link expired/already used/unreachable or without any account in it,
                    // stay in QR code scanner and tell user to get a new one
                    Log.w("$TAG Provisioning failed or no account has been configured, staying in QR code scanner")
                    provisioningFailed = false
                    lastFailedUrl = lastUrl
                    lastFailureTimestamp = System.currentTimeMillis()
                    showRedToast(R.string.abratel_qr_code_expired_or_invalid, R.drawable.warning_circle)
                    onErrorEvent.postValue(Event(true))
                } else {
                    Log.i("$TAG At least an account exists in Core, leaving assistant")
                    remoteProvisioningSuccessfulEvent.postValue(Event(true))
                }
            }
        }

        @WorkerThread
        override fun onQrcodeFound(core: Core, result: String?) {
            Log.i("$TAG QR Code found: [$result]")
            if (result == null) {
                showRedToast(R.string.assistant_qr_code_invalid_toast, R.drawable.warning_circle)
            } else {
                val url = LinphoneUtils.getRemoteProvisioningUrlFromUri(result)
                if (url == null) {
                    Log.e("$TAG The content of the QR Code [$result] doesn't seem to be a valid web URL")
                    showRedToast(R.string.assistant_qr_code_invalid_toast, R.drawable.warning_circle)
                    return
                }

                if (provisioningInProgress) {
                    Log.w("$TAG Provisioning already in progress, ignoring QR code")
                    return
                }
                val sinceLastFailure = System.currentTimeMillis() - lastFailureTimestamp
                if (url == lastFailedUrl && sinceLastFailure < FAILED_URL_COOLDOWN_MS) {
                    return
                }
                provisioningInProgress = true
                provisioningFailed = false
                lastUrl = url

                Log.i(
                    "$TAG Setting QR code URL [$url], restarting the Core outside of iterate() loop to apply configuration changes"
                )
                core.nativePreviewWindowId = null
                core.isVideoPreviewEnabled = false
                core.isQrcodeVideoPreviewEnabled = false
                if (org.linphone.abratel.AbratelActivation.isPortalLink(url)) {
                    // Abratel 68: applied by the app, without restarting the Core (waiting dialog on screen)
                    org.linphone.abratel.AbratelActivation.start(url) { ok, errorMessage ->
                        provisioningInProgress = false
                        if (ok) {
                            remoteProvisioningSuccessfulEvent.postValue(Event(true))
                        } else {
                            lastFailedUrl = url
                            lastFailureTimestamp = System.currentTimeMillis()
                            showRedToast(errorMessage, R.drawable.warning_circle)
                            onErrorEvent.postValue(Event(true))
                        }
                    }
                    return
                }
                // Any other link: the SDK applies it (Core restarted), the listener above follows it
                org.linphone.abratel.AbratelActivation.start(url)
            }
        }
    }

    init {
        coreContext.postOnCoreThread { core ->
            core.addListener(coreListener)

            val coreGlobalState = core.globalState
            if (coreGlobalState != GlobalState.On) {
                Log.e("$TAG Core isn't ON (current state is [$coreGlobalState]), video preview won't work!")
            }
        }
    }

    @UiThread
    override fun onCleared() {
        coreContext.postOnCoreThread { core ->
            core.removeListener(coreListener)
        }
        super.onCleared()
    }

    @UiThread
    fun setBackCamera() {
        coreContext.postOnCoreThread { core ->
            // Just in case, on some devices such as Xiaomi Redmi Note 5
            // this is required right after granting the CAMERA permission
            Log.i("$TAG Reloading video devices, might be needed if CAMERA permission was granted very recently")
            core.reloadVideoDevices()

            if (!coreContext.setBackCamera()) {
                for (camera in core.videoDevicesList) {
                    if (camera != "StaticImage: Static picture") {
                        Log.w("$TAG No back facing camera found, using first one available [$camera]")
                        coreContext.core.videoDevice = camera
                        return@postOnCoreThread
                    }
                }

                Log.e("$TAG No camera device found!")
            }
        }
    }
}
