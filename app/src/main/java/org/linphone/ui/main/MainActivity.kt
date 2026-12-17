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
package org.linphone.ui.main

import android.Manifest
import android.annotation.SuppressLint
import android.app.Dialog
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import android.os.PowerManager
import android.os.SystemClock
import android.view.Gravity
import android.view.ViewTreeObserver
import android.view.WindowManager
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.UiThread
import androidx.car.app.connection.CarConnection
import androidx.core.app.ActivityCompat
import androidx.core.os.bundleOf
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.updatePadding
import androidx.databinding.DataBindingUtil
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.lifecycleScope
import androidx.navigation.NavController
import androidx.navigation.NavDestination
import androidx.navigation.NavOptions
import androidx.navigation.findNavController
import kotlin.math.max
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.LinphoneApplication.Companion.corePreferences
import org.linphone.R
import org.linphone.abratel.AbratelPortal
import org.linphone.compatibility.Compatibility
import org.linphone.core.tools.Log
import org.linphone.databinding.MainActivityBinding
import org.linphone.ui.GenericActivity
import org.linphone.ui.assistant.AssistantActivity
import org.linphone.ui.main.chat.fragment.ConversationsListFragmentDirections
import org.linphone.ui.main.viewmodel.MainViewModel
import org.linphone.ui.main.viewmodel.SharedMainViewModel
import org.linphone.ui.welcome.WelcomeActivity
import org.linphone.utils.AppUtils
import org.linphone.utils.Event
import org.linphone.utils.FileUtils
import org.linphone.utils.LinphoneUtils
import androidx.core.content.edit
import org.linphone.ui.sso.SingleSignOnActivity

@UiThread
class MainActivity : GenericActivity() {
    companion object {
        private const val TAG = "[Main Activity]"

        private const val DEFAULT_FRAGMENT_KEY = "default_fragment"
        private const val CONTACTS_FRAGMENT_ID = 1
        private const val HISTORY_FRAGMENT_ID = 2
        private const val CHAT_FRAGMENT_ID = 3
        private const val MEETINGS_FRAGMENT_ID = 4

        // Abratel: see goToLatestVisitedFragment()
        private const val ABRATEL_NO_DEFAULT_FRAGMENT_ID = 0

        const val ARGUMENTS_CHAT = "Chat"
        const val ARGUMENTS_CONVERSATION_ID = "ConversationId"
    }

    private lateinit var binding: MainActivityBinding

    private lateinit var viewModel: MainViewModel

    private lateinit var sharedViewModel: SharedMainViewModel

    private var currentlyDisplayedAuthDialog: Dialog? = null

    private var navigatedToDefaultFragment = false

    private val destinationListener = object : NavController.OnDestinationChangedListener {
        override fun onDestinationChanged(
            controller: NavController,
            destination: NavDestination,
            arguments: Bundle?
        ) {
            Log.i("$TAG Latest visited fragment was restored")
            navigatedToDefaultFragment = true
            controller.removeOnDestinationChangedListener(this)
        }
    }

    private val postNotificationsPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { isGranted ->
        if (isGranted) {
            Log.i("$TAG POST_NOTIFICATIONS permission has been granted")
            viewModel.updateMissingPermissionAlert()
        } else {
            Log.w("$TAG POST_NOTIFICATIONS permission has been denied!")
        }
    }

    private val fullScreenIntentPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { isGranted ->
        if (isGranted) {
            Log.i("$TAG USE_FULL_SCREEN_INTENT permission has been granted")
            viewModel.updateMissingPermissionAlert()
        } else {
            Log.w("$TAG USE_FULL_SCREEN_INTENT permission has been denied!")
        }
    }

    private val accessLocalNetworkPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { isGranted ->
        if (isGranted) {
            Log.i("$TAG ACCESS_LOCAL_NETWORK permission has been granted")
            viewModel.updateMissingPermissionAlert()
        } else {
            Log.w("$TAG ACCESS_LOCAL_NETWORK permission has been denied!")
        }
    }

    @SuppressLint("InlinedApi")
    override fun onCreate(savedInstanceState: Bundle?) {
        // Must be done before the setContentView
        installSplashScreen()

        val sw600dpLand = resources.configuration.smallestScreenWidthDp >= 600 &&
                resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        if (sw600dpLand) {
            // Do not force white icons in status bar as it will use the app's background color depending on device light/dark theme
            Log.i("$TAG Device is in sw600dp-land configuration")
            enableEdgeToEdge()
        } else {
            enableEdgeToEdge(
                statusBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT) {
                    true // Force dark mode to always have white icons in status bar, black over orange isn't looking great
                }
            )
        }

        super.onCreate(savedInstanceState)

        binding = DataBindingUtil.setContentView(this, R.layout.main_activity)
        binding.lifecycleOwner = this
        setUpToastsArea(binding.toastsArea)

        // Will give the device's status bar background color
        ViewCompat.setOnApplyWindowInsetsListener(binding.notificationsArea) { v, windowInsets ->
            val insets = windowInsets.getInsets(WindowInsetsCompat.Type.systemBars())
            v.updatePadding(0, insets.top, 0, 0)
            windowInsets
        }

        ViewCompat.setOnApplyWindowInsetsListener(binding.mainNavContainer) { v, windowInsets ->
            val insets = windowInsets.getInsets(WindowInsetsCompat.Type.systemBars())
            val keyboard = windowInsets.getInsets(WindowInsetsCompat.Type.ime())
            v.updatePadding(insets.left, 0, insets.right, max(insets.bottom, keyboard.bottom))
            WindowInsetsCompat.CONSUMED
        }

        ViewCompat.setOnApplyWindowInsetsListener(binding.drawerMenuContent) { v, windowInsets ->
            val insets = windowInsets.getInsets(WindowInsetsCompat.Type.systemBars())
            v.updatePadding(insets.left, insets.top, insets.right, insets.bottom)
            WindowInsetsCompat.CONSUMED
        }

        while (!coreContext.isReady()) {
            Thread.sleep(50)
        }

        viewModel = run {
            ViewModelProvider(this)[MainViewModel::class.java]
        }
        binding.viewModel = viewModel

        sharedViewModel = run {
            ViewModelProvider(this)[SharedMainViewModel::class.java]
        }

        viewModel.goBackToCallEvent.observe(this) {
            it.consume {
                coreContext.showCallActivity()
            }
        }

        viewModel.openDrawerEvent.observe(this) {
            it.consume {
                openDrawerMenu()
            }
        }

        viewModel.askPostNotificationsPermissionEvent.observe(this) {
            it.consume {
                if (ActivityCompat.shouldShowRequestPermissionRationale(this, Manifest.permission.POST_NOTIFICATIONS)) {
                    Log.w("$TAG Asking for POST_NOTIFICATIONS permission")
                    postNotificationsPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                } else {
                    Log.e("$TAG Permission request for POST_NOTIFICATIONS will be automatically denied, go to android app settings instead")
                    goToAndroidPermissionSettings()
                }
            }
        }

        viewModel.askFullScreenIntentPermissionEvent.observe(this) {
            it.consume {
                if (ActivityCompat.shouldShowRequestPermissionRationale(this, Manifest.permission.USE_FULL_SCREEN_INTENT)) {
                    Log.w("$TAG Asking for USE_FULL_SCREEN_INTENT permission")
                    fullScreenIntentPermissionLauncher.launch(Manifest.permission.USE_FULL_SCREEN_INTENT)
                } else {
                    Log.e("$TAG Permission request for USE_FULL_SCREEN_INTENT will be automatically denied, go to manage app full screen intent android settings instead")
                    Compatibility.requestFullScreenIntentPermission(this)
                }
            }
        }

        viewModel.askAccessLocalNetworkPermissionEvent.observe(this) {
            it.consume {
                Log.w("$TAG Asking for ACCESS_LOCAL_NETWORK permission")
                accessLocalNetworkPermissionLauncher.launch(Manifest.permission.ACCESS_LOCAL_NETWORK)
            }
        }

        viewModel.showNewAccountToastEvent.observe(this) {
            it.consume {
                val message = getString(R.string.new_account_configured_toast)
                showGreenToast(message, R.drawable.user_circle)
            }
        }

        viewModel.startLoadingContactsEvent.observe(this) {
            it.consume {
                if (checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED) {
                    loadContacts()
                }
            }
        }

        viewModel.lastAccountRemovedEvent.observe(this) {
            it.consume {
                startActivity(Intent(this, AssistantActivity::class.java))
            }
        }

        viewModel.clearFilesOrTextPendingSharingEvent.observe(this) {
            it.consume {
                sharedViewModel.filesToShareFromIntent.value = arrayListOf()
                sharedViewModel.textToShareFromIntent.value = ""
            }
        }

        sharedViewModel.filesToShareFromIntent.observe(this) { list ->
            if (list.isNotEmpty()) {
                viewModel.addFilesPendingSharing(list)
            } else {
                viewModel.filesOrTextPendingSharingListCleared()
            }
        }

        sharedViewModel.textToShareFromIntent.observe(this) { text ->
            if (text.isNotEmpty()) {
                viewModel.addTextPendingSharing()
            } else {
                viewModel.filesOrTextPendingSharingListCleared()
            }
        }

        // Wait for latest visited fragment to be displayed before hiding the splashscreen
        binding.root.viewTreeObserver.addOnPreDrawListener(object : ViewTreeObserver.OnPreDrawListener {
            override fun onPreDraw(): Boolean {
                return if (navigatedToDefaultFragment) {
                    Log.i("$TAG Report UI has been fully drawn (TTFD)")
                    try {
                        reportFullyDrawn()
                    } catch (se: SecurityException) {
                        Log.e("$TAG Security exception when doing reportFullyDrawn(): $se")
                    }
                    binding.root.viewTreeObserver.removeOnPreDrawListener(this)
                    true
                } else {
                    false
                }
            }
        })
        coreContext.bearerAuthenticationRequestedEvent.observe(this) {
            it.consume { pair ->
                val serverUrl = pair.first
                val username = pair.second

                Log.i(
                    "$TAG Bearer auth request, navigating to Single Sign On Fragment with server URL [$serverUrl] and username [$username]"
                )
                val intent = Intent(this, SingleSignOnActivity::class.java)
                intent.putExtra(SingleSignOnActivity.INTENT_EXTRA_USERNAME, username)
                intent.putExtra(SingleSignOnActivity.INTENT_EXTRA_SERVER_URL, serverUrl)
                startActivity(intent)
            }
        }

        coreContext.digestAuthenticationRequestedEvent.observe(this) {
            it.consume { identity ->
                try {
                    if (coreContext.digestAuthInfoPendingPasswordUpdate != null) {
                        showAuthenticationRequestedDialog(identity)
                    }
                } catch (e: WindowManager.BadTokenException) {
                    Log.e("$TAG Failed to show authentication dialog: $e")
                }
            }
        }

        coreContext.clearAuthenticationRequestDialogEvent.observe(this) {
            it.consume {
                currentlyDisplayedAuthDialog?.dismiss()
            }
        }

        coreContext.showGreenToastEvent.observe(this) {
            it.consume { pair ->
                val message = getString(pair.first)
                val icon = pair.second
                showGreenToast(message, icon)
            }
        }

        coreContext.showRedToastEvent.observe(this) {
            it.consume { pair ->
                val message = getString(pair.first)
                val icon = pair.second
                showRedToast(message, icon)
            }
        }

        coreContext.abratelShowFormattedGreenToastEvent.observe(this) {
            it.consume { pair ->
                showGreenToast(pair.first, pair.second)
            }
        }

        coreContext.showFormattedRedToastEvent.observe(this) {
            it.consume { pair ->
                val message = pair.first
                val icon = pair.second
                showRedToast(message, icon)
            }
        }

        coreContext.provisioningAppliedEvent.observe(this) {
            it.consume {
                Log.i("$TAG Remote provisioning was applied, checking if theme has changed")
                checkMainColorTheme()
            }
        }

        coreContext.filesToExportToNativeMediaGalleryEvent.observe(this) {
            it.consume { files ->
                Log.i("$TAG Found [${files.size}] files to export to native media gallery")
                for (file in files) {
                    exportFileToNativeMediaGallery(file)
                }

                coreContext.postOnCoreThread {
                    coreContext.clearFilesToExportToNativeGallery()
                }
            }
        }

        CarConnection(this).type.observe(this) {
            val asString = when (it) {
                CarConnection.CONNECTION_TYPE_NOT_CONNECTED -> "NOT CONNECTED"
                CarConnection.CONNECTION_TYPE_PROJECTION -> "PROJECTION"
                CarConnection.CONNECTION_TYPE_NATIVE -> "NATIVE"
                else -> "UNEXPECTED ($it)"
            }
            Log.i("$TAG Car connection is [$asString]")
            val projection = it == CarConnection.CONNECTION_TYPE_PROJECTION
            coreContext.isConnectedToAndroidAuto = projection
        }

        coreContext.postOnCoreThread { core ->
            // Abratel: no Linphone welcome pages, go straight to the assistant (QR code)
            if (corePreferences.firstLaunch) {
                corePreferences.firstLaunch = false
            }
            if (corePreferences.firstLaunch) {
                Log.i("$TAG First time Linphone 6.0 has been started, showing Welcome activity")
                corePreferences.firstLaunch = false
                coreContext.postOnMainThread {
                    try {
                        startActivity(Intent(this, WelcomeActivity::class.java))
                    } catch (ise: IllegalStateException) {
                        Log.e("$TAG Can't start activity: $ise")
                    }
                }
            } else if (core.accountList.isEmpty()) {
                Log.w("$TAG No account found, showing Assistant activity")
                coreContext.postOnMainThread {
                    try {
                        val assistantIntent = Intent(this, AssistantActivity::class.java)
                        assistantIntent.putExtra(AssistantActivity.NO_ACCOUNT_EXTRA, true)
                        startActivity(assistantIntent)
                    } catch (ise: IllegalStateException) {
                        Log.e("$TAG Can't start activity: $ise")
                    }
                }
            }
        }
    }

    override fun onPostCreate(savedInstanceState: Bundle?) {
        super.onPostCreate(savedInstanceState)

        // Abratel: no chat: should anything ever navigate to the conversations screen, go back to Dial at once
        try {
            findNavController().addOnDestinationChangedListener { controller, destination, _ ->
                if (destination.id == R.id.conversationsListFragment) {
                    Log.w("$TAG Abratel: chat removed, leaving conversations screen")
                    val options = NavOptions.Builder().setPopUpTo(R.id.main_nav_graph, true).setLaunchSingleTop(true).build()
                    binding.root.post {
                        try {
                            controller.navigate(R.id.abratelDialerFragment, null, options)
                        } catch (e: Exception) {
                            Log.e("$TAG Abratel: can't leave conversations screen: $e")
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.e("$TAG Abratel: can't watch navigation: $e")
        }


        goToLatestVisitedFragment()

        // We don't want that intent to be handled upon rotation
        if (savedInstanceState == null && intent != null) {
            Log.d("$TAG savedInstanceState is null but intent isn't, handling it")
            handleIntent(intent)
        }
    }

    override fun onPause() {
        viewModel.enableAccountMonitoring(false)

        currentlyDisplayedAuthDialog?.dismiss()
        currentlyDisplayedAuthDialog = null

        // Abratel: asked again in onResume
        binding.root.removeCallbacks(abratelPermissionsRecheck)
        abratelPermissionsDialog?.dismiss()
        abratelPermissionsDialog = null

        val defaultFragmentId = when (sharedViewModel.currentlyDisplayedFragment.value) {
            R.id.contactsListFragment -> {
                CONTACTS_FRAGMENT_ID
            }
            R.id.historyListFragment -> {
                HISTORY_FRAGMENT_ID
            }
            R.id.conversationsListFragment -> {
                CHAT_FRAGMENT_ID
            }
            R.id.meetingsListFragment -> {
                MEETINGS_FRAGMENT_ID
            }
            else -> { // Default
                HISTORY_FRAGMENT_ID
            }
        }
        getPreferences(MODE_PRIVATE).edit {
            putInt(DEFAULT_FRAGMENT_KEY, defaultFragmentId)
        }
        Log.i("$TAG Stored [$defaultFragmentId] as default page")

        super.onPause()
    }

    override fun onResume() {
        super.onResume()

        viewModel.enableAccountMonitoring(true)
        viewModel.updateMissingPermissionAlert()
        viewModel.updateAccountsAndNetworkReachability()

        abratelCheckRequiredPermissions()

        // Abratel: our own "new version available" notice (at most once a day, never during a call)
        org.linphone.abratel.AbratelUpdateChecker.checkOnStart(this)
    }

    // Abratel: permissions without which calls are lost (no ring, no audio, no ring with the screen locked).
    // Checked at every resume: while anything is missing, a dialog lists exactly what is missing and asks for
    // it (or opens the right system settings page when Android won't ask again). "Not now" only hides it for
    // a short while, it comes back until everything is granted. Only once an account exists (the assistant
    // has its own permissions screen).
    private enum class AbratelRequirement {
        MICROPHONE, NOTIFICATIONS, CONTACTS, PHONE, FULL_SCREEN, BATTERY
    }

    private var abratelPermissionsDialog: androidx.appcompat.app.AlertDialog? = null

    private var abratelPermissionsRequestedAt = 0L

    private val abratelPermissionsRecheck = Runnable { abratelCheckRequiredPermissions() }

    private val abratelPermissionsLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) { results ->
        val denied = results.filterValues { !it }.keys
        Log.i("$TAG Abratel: required permissions answered, [${denied.size}] still denied")
        // Answered at once without any dialog: Android won't ask anymore, the app settings page is the only way
        if (denied.isNotEmpty() && SystemClock.elapsedRealtime() - abratelPermissionsRequestedAt < 600 &&
            denied.none { ActivityCompat.shouldShowRequestPermissionRationale(this, it) }
        ) {
            Log.w("$TAG Abratel: permission request automatically denied, opening app settings")
            goToAndroidPermissionSettings()
        }
    }

    private val abratelDeclaredPhonePermissions: List<String> by lazy {
        val phone = listOf(
            Manifest.permission.READ_PHONE_STATE,
            Manifest.permission.READ_PHONE_NUMBERS,
            Manifest.permission.CALL_PHONE,
            Manifest.permission.ANSWER_PHONE_CALLS
        )
        try {
            @Suppress("DEPRECATION")
            val declared = packageManager.getPackageInfo(packageName, PackageManager.GET_PERMISSIONS)
                .requestedPermissions.orEmpty().toSet()
            phone.filter { declared.contains(it) }
        } catch (e: Exception) {
            Log.e("$TAG Abratel: can't read declared permissions: $e")
            emptyList()
        }
    }

    private fun abratelIsDenied(permission: String): Boolean {
        return checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED
    }

    private fun abratelMissingRequirements(): List<AbratelRequirement> {
        val missing = arrayListOf<AbratelRequirement>()
        if (abratelIsDenied(Manifest.permission.RECORD_AUDIO)) missing.add(AbratelRequirement.MICROPHONE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            abratelIsDenied(Manifest.permission.POST_NOTIFICATIONS)
        ) {
            missing.add(AbratelRequirement.NOTIFICATIONS)
        }
        if (abratelIsDenied(Manifest.permission.READ_CONTACTS)) missing.add(AbratelRequirement.CONTACTS)
        if (abratelDeclaredPhonePermissions.any { abratelIsDenied(it) }) missing.add(AbratelRequirement.PHONE)
        if (!Compatibility.hasFullScreenIntentPermission(this)) missing.add(AbratelRequirement.FULL_SCREEN)
        val powerManager = getSystemService(POWER_SERVICE) as? PowerManager
        if (powerManager != null && !powerManager.isIgnoringBatteryOptimizations(packageName)) {
            missing.add(AbratelRequirement.BATTERY)
        }
        return missing
    }

    private fun abratelCheckRequiredPermissions() {
        binding.root.removeCallbacks(abratelPermissionsRecheck)
        coreContext.postOnCoreThread { core ->
            val hasAccount = core.accountList.isNotEmpty()
            coreContext.postOnMainThread {
                if (isFinishing || isDestroyed) return@postOnMainThread
                if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return@postOnMainThread
                val missing = if (hasAccount) abratelMissingRequirements() else emptyList()
                if (missing.isEmpty()) {
                    abratelPermissionsDialog?.dismiss()
                    abratelPermissionsDialog = null
                    return@postOnMainThread
                }
                Log.w("$TAG Abratel: required permissions missing $missing")
                abratelShowPermissionsDialog(missing)
            }
        }
    }

    private fun abratelShowPermissionsDialog(missing: List<AbratelRequirement>) {
        val message = StringBuilder(getString(R.string.abratel_permissions_message))
        for (requirement in missing) {
            val label = when (requirement) {
                AbratelRequirement.MICROPHONE -> R.string.abratel_permission_microphone
                AbratelRequirement.NOTIFICATIONS -> R.string.abratel_permission_notifications
                AbratelRequirement.CONTACTS -> R.string.abratel_permission_contacts
                AbratelRequirement.PHONE -> R.string.abratel_permission_phone
                AbratelRequirement.FULL_SCREEN -> R.string.abratel_permission_full_screen
                AbratelRequirement.BATTERY -> R.string.abratel_permission_battery
            }
            message.append("\n\n• ").append(getString(label))
        }
        message.append("\n\n").append(getString(R.string.abratel_permissions_settings_hint))
        if (missing.contains(AbratelRequirement.BATTERY) &&
            Build.MANUFACTURER.equals("xiaomi", ignoreCase = true)
        ) {
            message.append("\n\n").append(getString(R.string.abratel_battery_xiaomi))
        }

        val existing = abratelPermissionsDialog
        if (existing != null && existing.isShowing) {
            existing.setMessage(message.toString())
            return
        }
        val dialog = com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle(R.string.abratel_permissions_title)
            .setMessage(message.toString())
            .setCancelable(false)
            .setPositiveButton(R.string.abratel_permissions_allow) { _, _ ->
                abratelPermissionsDialog = null
                // One at a time, in the order of the list; the others are asked for when coming back
                abratelRequestRequirement(missing.first())
            }
            .setNegativeButton(R.string.abratel_permissions_later) { _, _ ->
                abratelPermissionsDialog = null
                binding.root.postDelayed(abratelPermissionsRecheck, 30_000L)
            }
            .create()
        dialog.setCanceledOnTouchOutside(false)
        abratelPermissionsDialog = dialog
        try {
            dialog.show()
        } catch (e: WindowManager.BadTokenException) {
            Log.e("$TAG Abratel: can't show required permissions dialog: $e")
            abratelPermissionsDialog = null
        }
    }

    private fun abratelRequestRequirement(requirement: AbratelRequirement) {
        when (requirement) {
            AbratelRequirement.MICROPHONE -> abratelRequestRuntime(arrayOf(Manifest.permission.RECORD_AUDIO))
            AbratelRequirement.NOTIFICATIONS -> abratelRequestRuntime(arrayOf(Manifest.permission.POST_NOTIFICATIONS))
            AbratelRequirement.CONTACTS -> abratelRequestRuntime(arrayOf(Manifest.permission.READ_CONTACTS))
            AbratelRequirement.PHONE -> abratelRequestRuntime(
                abratelDeclaredPhonePermissions.filter { abratelIsDenied(it) }.toTypedArray()
            )
            AbratelRequirement.FULL_SCREEN -> {
                if (!Compatibility.requestFullScreenIntentPermission(this)) goToAndroidPermissionSettings()
            }
            AbratelRequirement.BATTERY -> {
                try {
                    @SuppressLint("BatteryLife")
                    val intent = Intent(
                        android.provider.Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                        Uri.parse("package:$packageName")
                    )
                    startActivity(intent)
                } catch (e: Exception) {
                    Log.e("$TAG Abratel: can't open battery optimization request: $e")
                    try {
                        startActivity(Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    } catch (e2: Exception) {
                        Log.e("$TAG Abratel: can't open battery optimization settings: $e2")
                        goToAndroidPermissionSettings()
                    }
                }
            }
        }
    }

    private fun abratelRequestRuntime(permissions: Array<String>) {
        if (permissions.isEmpty()) return
        val prefs = getSharedPreferences("abratel", MODE_PRIVATE)
        val canAsk = permissions.any {
            !prefs.getBoolean("perm_asked_$it", false) || ActivityCompat.shouldShowRequestPermissionRationale(this, it)
        }
        if (!canAsk) {
            // Denied for good: Android won't show its dialog anymore
            Log.w("$TAG Abratel: permission ${permissions.toList()} can't be requested anymore, opening app settings")
            goToAndroidPermissionSettings()
            return
        }
        prefs.edit {
            for (permission in permissions) putBoolean("perm_asked_$permission", true)
        }
        abratelPermissionsRequestedAt = SystemClock.elapsedRealtime()
        try {
            abratelPermissionsLauncher.launch(permissions)
        } catch (e: Exception) {
            Log.e("$TAG Abratel: can't request permissions: $e")
            goToAndroidPermissionSettings()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        Log.d("$TAG Handling new intent")
        handleIntent(intent)
    }

    @SuppressLint("RtlHardcoded")
    fun toggleDrawerMenu() {
        if (binding.drawerMenu.isDrawerOpen(Gravity.LEFT)) {
            closeDrawerMenu()
        } else {
            openDrawerMenu()
        }
    }

    fun closeDrawerMenu() {
        binding.drawerMenu.closeDrawer(binding.drawerMenuContent, true)
    }

    private fun openDrawerMenu() {
        binding.drawerMenu.openDrawer(binding.drawerMenuContent, true)
    }

    fun findNavController(): NavController {
        return findNavController(R.id.main_nav_container)
    }

    fun loadContacts() {
        coreContext.contactsManager.loadContacts(this)
    }

    private fun goToLatestVisitedFragment() {
        try {
            // Prevent navigating to default fragment upon rotation (we only want to do it on first start)
            if (intent.action == Intent.ACTION_MAIN && intent.type == null && intent.data == null) {
                if (viewModel.mainIntentHandled) {
                    Log.d(
                        "$TAG Main intent without type nor data was already handled, do nothing"
                    )
                    navigatedToDefaultFragment = true
                    return
                } else {
                    viewModel.mainIntentHandled = true
                }

                // Abratel: the app always opens on the "Dial" tab (start destination of the nav graph);
                // navigating is only needed when Android restored another screen (activity or process
                // killed while in background)
                val navController = findNavController()
                if (navController.currentDestination?.id != R.id.abratelDialerFragment) {
                    Log.i("$TAG Navigating to dialer as landing screen")
                    val navOptions = NavOptions.Builder()
                        .setPopUpTo(R.id.main_nav_graph, true)
                        .setLaunchSingleTop(true)
                        .build()
                    navController.navigate(R.id.abratelDialerFragment, null, navOptions)
                }
                navigatedToDefaultFragment = true
                return
            }

            // Abratel: the last visited tab (still stored in onPause) is never restored at startup
            val defaultFragmentId = ABRATEL_NO_DEFAULT_FRAGMENT_ID
            Log.i(
                "$TAG Trying to navigate to set default destination [$defaultFragmentId]"
            )
            try {
                val navOptionsBuilder = NavOptions.Builder()
                navOptionsBuilder.setPopUpTo(R.id.historyListFragment, true)
                navOptionsBuilder.setLaunchSingleTop(true)
                val navOptions = navOptionsBuilder.build()
                val args = bundleOf()
                when (defaultFragmentId) {
                    CONTACTS_FRAGMENT_ID -> {
                        findNavController().addOnDestinationChangedListener(destinationListener)
                        findNavController().navigate(
                            R.id.contactsListFragment,
                            args,
                            navOptions
                        )
                    }
                    CHAT_FRAGMENT_ID -> {
                        findNavController().addOnDestinationChangedListener(destinationListener)
                        findNavController().navigate(
                            R.id.conversationsListFragment,
                            args,
                            navOptions
                        )
                    }
                    MEETINGS_FRAGMENT_ID -> {
                        findNavController().addOnDestinationChangedListener(destinationListener)
                        findNavController().navigate(
                            R.id.meetingsListFragment,
                            args,
                            navOptions
                        )
                    }
                    else -> {
                        Log.i("$TAG Default fragment is the same as the latest visited one")
                        navigatedToDefaultFragment = true
                    }
                }
            } catch (ise: IllegalStateException) {
                Log.e("$TAG Can't navigate to Conversations fragment: $ise")
            }
        } catch (ise: IllegalStateException) {
            Log.i("$TAG Failed to handle intent: $ise")
        }
    }

    private fun handleIntent(intent: Intent) {
        val extras = intent.extras
        val hasExtra = extras != null && !extras.isEmpty
        Log.i(
            "$TAG Handling intent action [${intent.action}], type [${intent.type}], data [${intent.data}] and has ${if (hasExtra) "extras" else "no extra"}"
        )

        val action = intent.action ?: return
        when (action) {
            // Abratel: no chat, nothing can be shared into the app (filters also removed from the manifest)
            Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE -> {
                Log.w("$TAG Abratel: chat removed, ignoring share intent")
            }
            Intent.ACTION_VIEW -> {
                val uri = intent.data?.toString() ?: ""
                if (uri.startsWith("linphone-config:")) {
                    handleConfigIntent(uri)
                } else {
                    handleCallIntent(intent)
                }
            }
            Intent.ACTION_DIAL, Intent.ACTION_CALL -> {
                handleCallIntent(intent)
            }
            Intent.ACTION_VIEW_LOCUS -> {
                Log.w("$TAG Abratel: chat removed, ignoring conversation locus intent")
            }
            else -> {
                handleMainIntent(intent)
            }
        }
    }

    private fun handleLocusOrShortcut(id: String) {
        Log.i("$TAG Found locus ID [$id]")
        if (id.isNotEmpty()) {
            Log.i("$TAG Navigating to conversation with ID [$id], computed from shortcut ID")
            sharedViewModel.showConversationEvent.value = Event(id)
        }
    }

    private fun handleMainIntent(intent: Intent) {
        // Abratel: no chat, a [Chat] extra (old notification / shortcut) never opens conversations
        if (intent.hasExtra(ARGUMENTS_CHAT)) {
            Log.w("$TAG Abratel: chat removed, ignoring [Chat] extra")
            return
        }
        coreContext.postOnCoreThread { core ->
            if (intent.hasExtra(ARGUMENTS_CHAT)) {
                Log.i("$TAG Intent has [Chat] extra")
                coreContext.postOnMainThread {
                    try {
                        Log.i("$TAG Trying to go to Conversations fragment")
                        val args = intent.extras
                        val conversationId = args?.getString(ARGUMENTS_CONVERSATION_ID, "")
                        if (conversationId.isNullOrEmpty()) {
                            Log.w("$TAG Found [Chat] extra but no conversation ID!")
                        } else {
                            Log.i("$TAG Found [Chat] extra with conversation ID [$conversationId]")
                            sharedViewModel.showConversationEvent.value = Event(conversationId)
                        }
                        args?.clear()

                        if (findNavController().currentDestination?.id == R.id.conversationsListFragment) {
                            Log.w(
                                "$TAG Current destination is already conversations list, skipping navigation"
                            )
                        } else {
                            val navOptionsBuilder = NavOptions.Builder()
                            navOptionsBuilder.setPopUpTo(
                                findNavController().currentDestination?.id ?: R.id.historyListFragment,
                                true
                            )
                            navOptionsBuilder.setLaunchSingleTop(true)
                            val navOptions = navOptionsBuilder.build()
                            findNavController().navigate(
                                R.id.conversationsListFragment,
                                args,
                                navOptions
                            )
                        }
                    } catch (ise: IllegalStateException) {
                        Log.e("$TAG Can't navigate to Conversations fragment: $ise")
                    }
                }
            }
        }
    }

    private fun handleSendIntent(intent: Intent, multiple: Boolean) {
        val parcelablesUri = arrayListOf<Uri>()
        if (multiple) {
            val parcelables =
                intent.getParcelableArrayListExtra<Parcelable>(Intent.EXTRA_STREAM)
            for (parcelable in parcelables.orEmpty()) {
                val uri = parcelable as? Uri
                if (uri != null) {
                    Log.i("$TAG Found URI [$uri] in parcelable extra list")
                    parcelablesUri.add(uri)
                }
            }
        } else {
            val uri = intent.getParcelableExtra<Parcelable>(Intent.EXTRA_STREAM) as? Uri
            if (uri != null) {
                Log.i("$TAG Found URI [$uri] in parcelable extra")
                parcelablesUri.add(uri)
            }
        }

        val list = arrayListOf<String>()
        lifecycleScope.launch {
            val deferred = arrayListOf<Deferred<String?>>()
            for (uri in parcelablesUri) {
                Log.i("$TAG Deferring copy from file [${uri.path}] to local storage")
                deferred.add(async { FileUtils.getFilePath(this@MainActivity, uri, false) })
            }

            if (binding.drawerMenu.isOpen) {
                Log.i("$TAG Drawer menu is opened, closing it")
                closeDrawerMenu()
            }
            if (findNavController().currentDestination?.id == R.id.conversationsListFragment) {
                if (sharedViewModel.displayedChatRoom != null) {
                    Log.w(
                        "$TAG Closing already opened conversation to prevent attaching file in it directly"
                    )
                    sharedViewModel.hideConversationEvent.value = Event(true)
                } else {
                    Log.i("$TAG No chat room currently displayed, nothing to close")
                }
            }

            val paths = deferred.awaitAll()
            for (path in paths) {
                Log.i("$TAG Found file to share [$path] in intent")
                if (path != null) list.add(path)
            }

            var textToShare = ""
            if (intent.type == "text/plain") {
                Log.i("$TAG Intent type is [${intent.type}], expecting text in Intent.EXTRA_TEXT")
                textToShare = intent.getStringExtra(Intent.EXTRA_TEXT).orEmpty()
                if (textToShare.isEmpty()) {
                    Log.e("$TAG Intent.EXTRA_TEXT not found in intent!")
                } else {
                    Log.i("$TAG Found extra text in intent, long of [${textToShare.length}]")
                }
            }

            if (list.isNotEmpty()) {
                sharedViewModel.filesToShareFromIntent.postValue(list)
            } else {
                if (textToShare.isNotEmpty()) {
                    Log.i("$TAG Found plain text to share")
                    sharedViewModel.textToShareFromIntent.postValue(textToShare)
                } else {
                    Log.w("$TAG Failed to find at least one file or text to share!")
                }
            }

            if (findNavController().currentDestination?.id == R.id.debugFragment) {
                Log.i(
                    "$TAG App is already started and in debug fragment, navigating to conversations list"
                )
                val conversationId = parseShortcutIfAny(intent)
                if (conversationId != null) {
                    Log.i(
                        "$TAG Navigating from debug to conversation with ID [$conversationId], computed from shortcut ID"
                    )
                    sharedViewModel.showConversationEvent.postValue(Event(conversationId))
                }

                val action = ConversationsListFragmentDirections.actionGlobalConversationsListFragment()
                val options = NavOptions.Builder()
                options.apply {
                    setPopUpTo(R.id.helpFragment, true)
                    setLaunchSingleTop(true)
                }
                findNavController().navigate(action, options.build())
            } else {
                val conversationId = parseShortcutIfAny(intent)
                if (conversationId != null) {
                    Log.i(
                        "$TAG Navigating to conversation with conversation ID [$conversationId] addresses, computed from shortcut ID"
                    )
                    sharedViewModel.showConversationEvent.postValue(Event(conversationId))
                }

                if (findNavController().currentDestination?.id == R.id.conversationsListFragment) {
                    Log.w(
                        "$TAG Current destination is already conversations list, skipping navigation"
                    )
                } else {
                    val action = ConversationsListFragmentDirections.actionGlobalConversationsListFragment()
                    findNavController().navigate(action)
                }
            }
        }
    }

    private fun parseShortcutIfAny(intent: Intent): String? {
        val shortcutId = intent.getStringExtra("android.intent.extra.shortcut.ID") // Intent.EXTRA_SHORTCUT_ID
        if (shortcutId != null) {
            Log.i("$TAG Found shortcut ID [$shortcutId]")
            return shortcutId
        } else {
            Log.i("$TAG No shortcut ID was found")
        }
        return null
    }

    private fun handleCallIntent(intent: Intent) {
        val uri = intent.data?.toString()
        if (uri.isNullOrEmpty()) {
            Log.e("$TAG Intent data is null or empty, can't process [${intent.action}] intent")
            return
        }

        Log.i("$TAG Found URI [$uri] as data for intent [${intent.action}]")
        val sipUriToCall = when {
            uri.startsWith("tel:") -> uri.substring("tel:".length)
            uri.startsWith("callto:") -> uri.substring("callto:".length)
            uri.startsWith("sip-linphone:") -> uri.replace("sip-linphone:", "sip:")
            uri.startsWith("linphone-sip:") -> uri.replace("linphone-sip:", "sip:")
            uri.startsWith("sips-linphone:") -> uri.replace("sips-linphone:", "sips:")
            uri.startsWith("linphone-sips:") -> uri.replace("linphone-sips:", "sips:")
            else -> uri.replace("%40", "@") // Unescape @ character if needed
        }

        coreContext.postOnCoreThread {
            val address = coreContext.core.interpretUrl(
                sipUriToCall,
                LinphoneUtils.applyInternationalPrefix()
            )
            Log.i("$TAG Interpreted SIP URI is [${address?.asStringUriOnly()}]")
            if (address != null) {
                // Skip network reachability test, this code will be called too soon
                coreContext.startAudioCall(address, skipNetworkReachabilityTest = true)
            }
        }
    }

    private fun handleConfigIntent(uri: String) {
        Log.i("$TAG Trying to parse config intent [$uri] as remote provisioning URL")
        val url = LinphoneUtils.getRemoteProvisioningUrlFromUri(uri)
        if (url == null) {
            Log.e("$TAG Couldn't parse URI [$uri] into a valid remote provisioning URL, aborting")
            return
        }

        coreContext.postOnCoreThread { core ->
            core.provisioningUri = LinphoneUtils.abratelSlotUrl(core, url)
            Log.w("$TAG Remote provisioning URL set to [$url], restarting Core now")
            core.stop()
            Log.i("$TAG Core has been stopped, let's restart it")
            core.start()
            Log.i("$TAG Core has been restarted")
        }
    }

    private fun showAuthenticationRequestedDialog(identity: String) {
        if (isFinishing || isDestroyed) return
        currentlyDisplayedAuthDialog?.dismiss()

        // Abratel: nobody types the extension password (it is random and delivered by the portal), so instead
        // of asking for it we explain how to configure the extension again, with three ways out:
        // - "Receber nova configuração por e-mail": the portal mails a new setup to the company's registered e-mail;
        // - "Gerar nova ativação": portal opened right at the app activation of this extension;
        // - "Abrir o portal": portal home.
        // Build 62 crashed here on a real phone: every action is now guarded (no browser, activity finishing...).
        val username = identity.substringAfter("sip:").substringBefore("@")
        val label = AppUtils.getFormattedString(
            R.string.account_settings_dialog_invalid_password_message,
            LinphoneUtils.abratelExtensionOnly(username)
        )
        val activationUrl = AbratelPortal.activationUrl(AbratelPortal.extensionFromUsername(username))
        try {
            val builder = com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            val view = layoutInflater.inflate(R.layout.abratel_reconfigure_dialog, null)
            view.findViewById<android.widget.TextView>(R.id.abratel_reconfigure_message).text = label
            val dialog = builder
                .setTitle(R.string.account_settings_dialog_invalid_password_title)
                .setView(view)
                .setNegativeButton(R.string.abratel_support_close, null)
                .create()
            view.findViewById<android.view.View>(R.id.abratel_reconfigure_email).setOnClickListener {
                Log.i("$TAG Abratel: asking the portal for a new setup e-mail")
                abratelSafely { org.linphone.abratel.AbratelResendConfig.request(this) }
                dialog.dismiss()
            }
            view.findViewById<android.view.View>(R.id.abratel_reconfigure_activation).setOnClickListener {
                Log.i("$TAG Abratel: opening the portal at the app activation of the extension")
                abratelSafely { AbratelPortal.open(this, activationUrl) }
                dialog.dismiss()
            }
            view.findViewById<android.view.View>(R.id.abratel_reconfigure_portal).setOnClickListener {
                Log.i("$TAG Abratel: opening the customer portal")
                abratelSafely { AbratelPortal.open(this, AbratelPortal.PORTAL_URL) }
                dialog.dismiss()
            }
            dialog.show()
            currentlyDisplayedAuthDialog = dialog
        } catch (e: Exception) {
            Log.e("$TAG Failed to show authentication dialog: $e")
        }
    }

    private fun abratelSafely(action: () -> Unit) {
        try {
            if (!isFinishing && !isDestroyed) action()
        } catch (e: Exception) {
            Log.e("$TAG Abratel: action failed: $e")
        }
    }

    private fun exportFileToNativeMediaGallery(filePath: String) {
        lifecycleScope.launch {
            withContext(Dispatchers.IO) {
                Log.i("$TAG Export file [$filePath] to Android's MediaStore")
                val mediaStorePath = FileUtils.addContentToMediaStore(filePath)
                if (mediaStorePath.isNotEmpty()) {
                    Log.i("$TAG File [$filePath] has been successfully exported to MediaStore")
                } else {
                    Log.e("$TAG Failed to export file [$filePath] to MediaStore!")
                }
            }
        }
    }
}
