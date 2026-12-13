package org.linphone.abratel

import androidx.annotation.AnyThread
import androidx.annotation.WorkerThread
import org.linphone.core.Core
import org.linphone.core.Friend

// Abratel: finds the contact (company or local) of a dialed / calling number when the SDK lookup didn't:
// extensions match exactly (any domain), phone numbers match ignoring formatting, the trunk "0", the carrier
// code ("0 15 31 ...") and the country code 55 ("+55 31 3237-2240" == "3132372240" == "031 3237 2240").
object AbratelNumberMatch {
    private const val MIN_DIGITS = 3

    // Comparable forms of a number: digits only, without leading zeros nor 55; plus, when it was dialed with
    // a carrier code (0 + 2 digits + area code + number), the same without that code
    @AnyThread
    fun keys(raw: String): Set<String> {
        val digits = raw.filter { it.isDigit() }
        if (digits.length < MIN_DIGITS) return emptySet()
        val keys = HashSet<String>()
        var d = digits.trimStart('0')
        if (d.startsWith("55") && d.length >= 12) d = d.substring(2)
        if (d.length >= MIN_DIGITS) keys.add(d)
        if (digits.startsWith("0") && !digits.startsWith("00") && d.length in 12..13) {
            keys.add(d.substring(2))
        }
        return keys
    }

    // Index (comparable number / exact user -> contact), rebuilt when the contacts change or after a minute:
    // this lookup runs for every unknown number of the history, it must not walk all contacts each time
    private val byKey = HashMap<String, Friend>()
    private val byUser = HashMap<String, Friend>()
    private var indexSignature = ""
    private var indexBuiltAt = 0L
    private const val INDEX_MAX_AGE_MS = 60_000L

    @WorkerThread
    private fun ensureIndex(core: Core) {
        val lists = core.friendsLists
        var total = 0
        for (list in lists) total += list.friends.size
        val signature = "${lists.size}|$total"
        val now = android.os.SystemClock.elapsedRealtime()
        if (signature == indexSignature && now - indexBuiltAt < INDEX_MAX_AGE_MS) return
        indexSignature = signature
        indexBuiltAt = now
        byKey.clear()
        byUser.clear()
        for (list in lists) {
            for (friend in list.friends) {
                for (address in friend.addresses) {
                    val user = address.username ?: continue
                    byUser.putIfAbsent(user, friend)
                    if (user.all { it.isDigit() || it == '+' }) {
                        for (key in keys(user)) byKey.putIfAbsent(key, friend)
                    }
                }
                for (number in friend.phoneNumbers) {
                    for (key in keys(number)) byKey.putIfAbsent(key, friend)
                }
            }
        }
    }

    @WorkerThread
    fun find(core: Core, username: String?): Friend? {
        val user = username.orEmpty().trim()
        if (user.isEmpty()) return null
        ensureIndex(core)
        byUser[user]?.let { return it }
        if (!user.all { it.isDigit() || it == '+' }) return null
        for (key in keys(user)) {
            byKey[key]?.let { return it }
        }
        return null
    }
}
