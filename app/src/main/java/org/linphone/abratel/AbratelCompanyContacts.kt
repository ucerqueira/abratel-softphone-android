package org.linphone.abratel

import android.content.Context
import android.os.SystemClock
import androidx.annotation.AnyThread
import androidx.annotation.WorkerThread
import androidx.core.content.edit
import androidx.lifecycle.MutableLiveData
import java.io.File
import java.security.MessageDigest
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.R
import org.linphone.core.Core
import org.linphone.core.Factory
import org.linphone.core.Friend
import org.linphone.core.FriendList
import org.linphone.core.SubscribePolicy
import org.linphone.core.tools.Log
import org.linphone.utils.LinphoneUtils

// Abratel: company contacts (every extension of the customer's PBX).
// The activation config brings [ui] abratel_contacts_url (https URL with a per-device key); the portal answers
// {"versao": <int>, "empresa": "<company>", "contatos": [{"nome": "...", "ramal": "...", ...}]}.
// The extensions live in a friend list of their own inside the Core, kept only in memory and rebuilt from
// our cache file at each start: that way the Contacts tab, the search and the name shown in calls, history
// and notifications work like for any other contact, and nothing is written to the phone's address book.
// These contacts are read-only in the app (see isCompanyFriend).
// All the state below belongs to the Core thread. The URL holds a key: it is never logged.
object AbratelCompanyContacts {
    private const val TAG = "[Abratel Company Contacts]"
    private const val LOGCAT_TAG = "AbratelSoftphone" // Always visible in logcat, used by the emulator test

    const val FRIEND_LIST_NAME = "Abratel company contacts"
    private const val REF_KEY_PREFIX = "abratel-company-"
    private const val CACHE_FILE = "abratel-company-contacts.json"

    private const val PREFS = "abratel"
    private const val KEY_NOT_FOUND_AT = "contacts_not_found_at"
    private const val KEY_NOT_FOUND_URL = "contacts_not_found_url"

    // Contacts tab opened: fetch again when the list is older than this
    const val MAX_AGE_CONTACTS_TAB_MS = 5L * 60 * 1000
    // Registration refreshed (the PBX asks for it every 10 minutes) or app back on screen
    const val MAX_AGE_BACKGROUND_MS = 30L * 60 * 1000
    // Portal allows 120 requests per 10 minutes per IP address (a whole office may be behind one address)
    private const val MIN_ATTEMPT_INTERVAL_MS = 20L * 1000
    // Key no longer accepted (extension removed or activated on another phone): ask again only much later
    private const val NOT_FOUND_RETRY_MS = 6L * 60 * 60 * 1000
    private const val TIMEOUT_MS = 8000
    private const val MAX_RESPONSE_CHARS = 1024 * 1024
    private const val MAX_CONTACTS = 5000
    private const val MAX_NAME_LENGTH = 120
    private val EXTENSION_REGEX = Regex("^[A-Za-z0-9*+._-]{1,32}$")

    // What the Contacts tab tells the user: OK (list shown, or still loading), NOT_CONFIGURED (the activation of
    // this phone is older than the company contacts and brings no list address) or NOT_FOUND (the portal no
    // longer accepts the key of this phone). In both last cases a new activation fixes it.
    enum class Status { OK, NOT_CONFIGURED, NOT_FOUND }

    val status = MutableLiveData(Status.OK)

    private data class Contact(val name: String, val extension: String)

    private data class Directory(val company: String, val contacts: List<Contact>)

    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())

    private var urlHash = ""
    private var directory: Directory? = null
    private var appliedSignature = ""
    private var lastSuccess = 0L
    private var lastAttempt = 0L
    private var fetching = false
    private val friendsByExtension = HashMap<String, Friend>()

    @AnyThread
    fun isCompanyFriend(friend: Friend?): Boolean {
        return friend?.refKey?.startsWith(REF_KEY_PREFIX) == true
    }

    // Small text under the name in the contacts list, empty for any other contact
    @WorkerThread
    fun getLabel(friend: Friend): String {
        if (!isCompanyFriend(friend)) return ""
        val extension = friend.refKey.orEmpty().removePrefix(REF_KEY_PREFIX)
        val company = friend.organization.orEmpty()
        val context = coreContext.context
        return if (company.isEmpty()) {
            context.getString(R.string.abratel_company_contact_label, extension)
        } else {
            context.getString(R.string.abratel_company_contact_label_with_company, extension, company)
        }
    }

    // The PBX may present the caller with another domain (or its IP address): extensions also match by number
    @WorkerThread
    fun findByExtension(username: String?): Friend? {
        if (username.isNullOrEmpty()) return null
        return friendsByExtension[username]
    }

    @AnyThread
    fun refresh(maxAgeMs: Long) {
        if (!coreContext.isReady()) return
        coreContext.postOnCoreThread { core ->
            refreshOnCoreThread(core, maxAgeMs)
        }
    }

    @WorkerThread
    fun onCoreStopped() {
        // The Core (and its friend lists) is gone, a new one starts from the cache file
        urlHash = ""
        directory = null
        appliedSignature = ""
        friendsByExtension.clear()
    }

    @WorkerThread
    fun refreshOnCoreThread(core: Core, maxAgeMs: Long) {
        try {
            val url = core.config.getString("ui", "abratel_contacts_url", "").orEmpty().trim()
            if (url.isEmpty()) {
                // Only for the Abratel extension: a phone with manual accounts only has no company list to miss
                setStatus(if (AbratelManualAccounts.abratelAccount(core) != null) Status.NOT_CONFIGURED else Status.OK)
                // Activation without company contacts (or account removed)
                if (urlHash.isNotEmpty() || directory != null || cacheFile().exists()) {
                    urlHash = ""
                    directory = null
                    cacheFile().delete()
                    apply(core)
                }
                return
            }

            val hash = sha256(url)
            if (hash != urlHash) {
                // First time since the app started, or a new activation: never show the list of another key
                urlHash = hash
                lastSuccess = 0L
                lastAttempt = 0L
                directory = readCache(hash)
                if (directory == null) cacheFile().delete()
                android.util.Log.i(LOGCAT_TAG, "company contacts: [${directory?.contacts?.size ?: 0}] in cache")
            }
            // Also here because the account may have arrived after the list
            apply(core)
            val notFound = coreContext.context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString(KEY_NOT_FOUND_URL, "") == hash
            setStatus(if (notFound && directory == null) Status.NOT_FOUND else Status.OK)

            if (fetching) return
            val now = SystemClock.elapsedRealtime()
            if (lastSuccess != 0L && now - lastSuccess < maxAgeMs) return
            if (lastAttempt != 0L && now - lastAttempt < MIN_ATTEMPT_INTERVAL_MS) return
            val prefs = coreContext.context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            if (prefs.getString(KEY_NOT_FOUND_URL, "") == hash) {
                val since = System.currentTimeMillis() - prefs.getLong(KEY_NOT_FOUND_AT, 0L)
                if (since in 0 until NOT_FOUND_RETRY_MS) return
            }

            fetching = true
            lastAttempt = now
            scope.launch {
                var code = 0
                var fetched: Directory? = null
                try {
                    val response = AbratelHttp.request(url, null, TIMEOUT_MS, MAX_RESPONSE_CHARS)
                    code = response.code
                    if (code == 200) fetched = parse(response.body)
                } catch (e: Exception) {
                    // No network, portal unreachable, unexpected answer...: the last good list stays
                    // (the exception isn't logged, its message may hold the URL)
                }
                coreContext.postOnCoreThread { c ->
                    fetching = false
                    onFetched(c, hash, code, fetched)
                }
            }
        } catch (e: Exception) {
            Log.e("$TAG Unexpected error [${e.javaClass.simpleName}]")
        }
    }

    @WorkerThread
    private fun onFetched(core: Core, hash: String, code: Int, fetched: Directory?) {
        if (hash != urlHash) return // Another activation took place meanwhile

        val prefs = coreContext.context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        try {
            if (code == 401 || code == 403 || code == 404) {
                android.util.Log.i(LOGCAT_TAG, "company contacts: key no longer accepted, list removed")
                prefs.edit {
                    putString(KEY_NOT_FOUND_URL, hash)
                    putLong(KEY_NOT_FOUND_AT, System.currentTimeMillis())
                }
                directory = null
                cacheFile().delete()
                apply(core)
                setStatus(Status.NOT_FOUND)
            } else if (fetched == null) {
                android.util.Log.i(LOGCAT_TAG, "company contacts: update failed [$code], keeping the last list")
            } else {
                lastSuccess = SystemClock.elapsedRealtime()
                if (prefs.contains(KEY_NOT_FOUND_URL)) {
                    prefs.edit {
                        remove(KEY_NOT_FOUND_URL)
                        remove(KEY_NOT_FOUND_AT)
                    }
                }
                if (fetched == directory) {
                    android.util.Log.i(LOGCAT_TAG, "company contacts: [${fetched.contacts.size}] from server, no change")
                } else {
                    android.util.Log.i(LOGCAT_TAG, "company contacts: [${fetched.contacts.size}] from server, list updated")
                    directory = fetched
                    writeCache(hash, fetched)
                }
                apply(core)
                setStatus(Status.OK)
            }
        } catch (e: Exception) {
            Log.e("$TAG Unexpected error [${e.javaClass.simpleName}]")
        }
    }

    @AnyThread
    private fun setStatus(value: Status) {
        if (status.value != value) {
            android.util.Log.i(LOGCAT_TAG, "company contacts: status [$value]")
            status.postValue(value)
        }
    }

    // Makes the Core friend list match the directory: new extensions are added, renamed ones replaced, missing ones removed
    @WorkerThread
    private fun apply(core: Core) {
        // Only for the Abratel extension, never a manual account (even when that one is the default for calls)
        val identity = AbratelManualAccounts.abratelAccount(core)?.params?.identityAddress
        val domain = identity?.domain.orEmpty()
        val ownExtension = ownExtension(identity?.username.orEmpty())
        val current = directory
        val existingList = core.getFriendListByName(FRIEND_LIST_NAME)

        val signature = "$domain|$ownExtension|${current.hashCode()}|${current?.contacts?.size}"
        if (signature == appliedSignature && (existingList != null || friendsByExtension.isEmpty())) return
        appliedSignature = signature

        val wanted = LinkedHashMap<String, Contact>()
        if (current != null && domain.isNotEmpty()) {
            for (contact in current.contacts) {
                // The extension of this phone isn't a contact
                if (contact.extension != ownExtension) wanted[contact.extension] = contact
            }
        }
        val company = current?.company.orEmpty()

        val changed = HashSet<String>()
        val kept = HashSet<String>()
        if (existingList != null) {
            for (friend in existingList.friends) {
                val extension = friend.refKey.orEmpty().removePrefix(REF_KEY_PREFIX)
                val contact = wanted[extension]
                if (contact != null && !kept.contains(extension) && friend.name == contact.name &&
                    friend.organization.orEmpty() == company && friend.address?.domain == domain
                ) {
                    kept.add(extension)
                    friendsByExtension[extension] = friend
                } else {
                    existingList.removeFriend(friend)
                    changed.add(extension)
                }
            }
        }
        friendsByExtension.keys.retainAll(kept)

        if (wanted.isEmpty()) {
            if (existingList != null) {
                core.removeFriendList(existingList)
                Log.i("$TAG Friend list removed")
            }
        } else {
            val list = existingList ?: core.createFriendList()
            if (existingList == null) {
                list.isDatabaseStorageEnabled = false // Rebuilt from our cache file at each start
                list.displayName = FRIEND_LIST_NAME
                list.type = FriendList.Type.Default
                core.addFriendList(list)
                Log.i("$TAG Friend list created")
            }
            for ((extension, contact) in wanted) {
                if (kept.contains(extension)) continue
                val address = Factory.instance().createAddress("sip:$extension@$domain") ?: continue
                val friend = core.createFriend()
                friend.refKey = REF_KEY_PREFIX + extension
                friend.name = contact.name
                if (company.isNotEmpty()) friend.organization = company
                friend.addAddress(address)
                friend.isSubscribesEnabled = false
                friend.incSubscribePolicy = SubscribePolicy.SPDeny
                list.addLocalFriend(friend)
                friendsByExtension[extension] = friend
                changed.add(extension)
            }
        }

        if (changed.isNotEmpty()) {
            Log.i("$TAG [${friendsByExtension.size}] company contacts, [${changed.size}] added, changed or removed")
            android.util.Log.i(LOGCAT_TAG, "company contacts: [${friendsByExtension.size}] in the contacts list")
            coreContext.contactsManager.abratelCompanyContactsChanged(changed)
        }
    }

    // "928_app" (phone), "928_pc" (computer): the extension is 928
    @AnyThread
    private fun ownExtension(user: String): String {
        for (suffix in arrayOf("_app", "_pc", "_cel")) {
            if (user.endsWith(suffix) && user.length > suffix.length) return user.dropLast(suffix.length)
        }
        return user
    }

    // Throws when the answer isn't the expected JSON (the caller keeps the last good list)
    @AnyThread
    private fun parse(body: String): Directory {
        val json = JSONObject(body)
        return Directory(json.optString("empresa", "").trim().take(MAX_NAME_LENGTH), parseContacts(json.getJSONArray("contatos")))
    }

    @AnyThread
    private fun parseContacts(array: JSONArray): List<Contact> {
        val contacts = ArrayList<Contact>()
        val seen = HashSet<String>()
        for (i in 0 until array.length()) {
            if (contacts.size >= MAX_CONTACTS) break
            val item = array.optJSONObject(i) ?: continue
            val extension = item.optString("ramal", "").trim()
            if (!EXTENSION_REGEX.matches(extension) || !seen.add(extension)) continue
            val name = item.optString("nome", "").trim().take(MAX_NAME_LENGTH)
            contacts.add(Contact(name.ifEmpty { extension }, extension))
        }
        return contacts
    }

    private fun cacheFile(): File {
        return File(coreContext.context.filesDir, CACHE_FILE)
    }

    // Only the list fetched with the current key is accepted
    @WorkerThread
    private fun readCache(hash: String): Directory? {
        try {
            val file = cacheFile()
            if (!file.exists()) return null
            val json = JSONObject(file.readText(Charsets.UTF_8))
            if (json.optString("chave", "") != hash) return null
            return parse(json.toString())
        } catch (e: Exception) {
            Log.w("$TAG Cache file can't be used [${e.javaClass.simpleName}]")
        }
        return null
    }

    @WorkerThread
    private fun writeCache(hash: String, directory: Directory) {
        try {
            val array = JSONArray()
            for (contact in directory.contacts) {
                array.put(JSONObject().put("nome", contact.name).put("ramal", contact.extension))
            }
            // "chave" is the SHA-256 of the URL, never the URL itself
            val json = JSONObject().put("chave", hash).put("empresa", directory.company).put("contatos", array)
            val file = cacheFile()
            val temporary = File(file.parentFile, "$CACHE_FILE.tmp")
            temporary.writeText(json.toString(), Charsets.UTF_8)
            if (!temporary.renameTo(file)) temporary.delete()
        } catch (e: Exception) {
            Log.w("$TAG Cache file can't be written [${e.javaClass.simpleName}]")
        }
    }

    @AnyThread
    private fun sha256(text: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }
}
