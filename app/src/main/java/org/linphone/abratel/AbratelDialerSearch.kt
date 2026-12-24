package org.linphone.abratel

import androidx.annotation.AnyThread
import androidx.annotation.WorkerThread
import java.text.Normalizer
import java.util.Locale
import org.linphone.core.Core
import org.linphone.core.Friend

// Abratel: contact search of the Dial tab. Digits typed on the keypad match names the T9 way (2 = abc,
// 3 = def...: "262" finds "Ana") and numbers / extensions containing them; letters typed with the keyboard
// button match names as plain text (accents and case ignored).
object AbratelDialerSearch {
    private const val MAX_RESULTS = 30

    // fromHistory: the number comes from the call history (shown first, right away); the others come from the contacts
    data class Match(val name: String, val number: String, val fromHistory: Boolean = false) {
        val label: String
            get() = if (name.isNotEmpty() && name != number) "$name · $number" else number
    }

    // Abratel 70: one line per number of the call history, most recent call first
    data class HistoryEntry(val number: String, val name: String, val calls: Int)

    private const val MAX_HISTORY_NUMBERS = 80
    private const val MAX_HISTORY_LOGS = 600
    const val MAX_HISTORY_RESULTS = 8

    @AnyThread
    fun digitsOf(text: String): String = text.filter { it.isDigit() }

    // Same number written two ways ("32991234567" and "+5532991234567"): equal digits, or one ends with the other
    @AnyThread
    fun sameNumber(a: String, b: String): Boolean {
        val da = digitsOf(a)
        val db = digitsOf(b)
        if (da.isEmpty() || db.isEmpty()) return a.trim().equals(b.trim(), ignoreCase = true)
        if (da == db) return true
        return minOf(da.length, db.length) >= 8 && (da.endsWith(db) || db.endsWith(da))
    }

    // Numbers of the call history (both directions), most recent first, each number once. Fast: no contact lookup.
    @WorkerThread
    fun history(core: Core): List<HistoryEntry> {
        val order = ArrayList<String>()
        val calls = HashMap<String, Int>()
        var read = 0
        for (log in core.callLogs) {
            if (read++ >= MAX_HISTORY_LOGS) break
            val number = org.linphone.utils.LinphoneUtils.abratelExtensionOnly(log.remoteAddress.username.orEmpty()).trim()
            if (number.isEmpty()) continue
            val known = order.firstOrNull { it == number }
            if (known == null) {
                if (order.size >= MAX_HISTORY_NUMBERS) continue
                order.add(number)
                calls[number] = 1
            } else {
                calls[number] = (calls[number] ?: 0) + 1
            }
        }
        return order.map { HistoryEntry(it, "", calls[it] ?: 1) }
    }

    // Names of the contacts for the numbers of the history (one pass over the contacts: the slow part)
    @WorkerThread
    fun historyWithNames(core: Core, entries: List<HistoryEntry>): List<HistoryEntry> {
        if (entries.isEmpty()) return entries
        val names = HashMap<String, String>()
        val pending = entries.map { it.number }.toMutableList()
        loop@ for (list in core.friendsLists) {
            for (friend in list.friends) {
                if (pending.isEmpty()) break@loop
                val name = friend.name.orEmpty().trim()
                if (name.isEmpty()) continue
                val numbers = ArrayList<String>()
                for (address in friend.addresses) address.username?.let { numbers.add(LinphoneDisplay.number(it)) }
                for (phone in friend.phoneNumbers) numbers.add(phone)
                val found = pending.filter { wanted -> numbers.any { sameNumber(it, wanted) } }
                for (number in found) {
                    names[number] = name
                    pending.remove(number)
                }
            }
        }
        return entries.map { if (names[it.number] != null) it.copy(name = names[it.number].orEmpty()) else it }
    }

    // Abratel 70: suggestions from the call history for what was typed. Numbers starting with the digits first, then
    // numbers containing them; inside each group the most recent call first. Letters match the contact's name.
    @AnyThread
    fun searchHistory(entries: List<HistoryEntry>, query: String): List<Match> {
        val q = query.trim()
        if (q.isEmpty() || entries.isEmpty()) return emptyList()
        val byText = q.any { it.isLetter() }
        val text = normalize(q)
        val typed = q.filter { it.isDigit() || it == '*' || it == '#' || it == '+' }
        if (!byText && typed.isEmpty()) return emptyList()
        val first = ArrayList<Match>()
        val others = ArrayList<Match>()
        for (entry in entries) {
            var starts = false
            var matches = false
            if (byText) {
                if (entry.name.isEmpty()) continue
                val normalizedName = normalize(entry.name)
                starts = normalizedName.startsWith(text) ||
                    normalizedName.split(Regex("[^\\p{L}\\p{N}]+")).any { it.isNotEmpty() && it.startsWith(text) }
                matches = starts || normalizedName.contains(text)
            } else {
                starts = entry.number.startsWith(typed)
                matches = starts || entry.number.contains(typed)
            }
            if (!matches) continue
            val match = Match(entry.name, entry.number, true)
            if (starts) first.add(match) else others.add(match)
        }
        return (first + others).take(MAX_HISTORY_RESULTS)
    }

    // History first, as it is; the contacts below it. A contact that is already there as a history line is not
    // repeated: its name goes to that line.
    @AnyThread
    fun merge(history: List<Match>, contacts: List<Match>): List<Match> {
        if (contacts.isEmpty()) return history
        val top = history.toMutableList()
        val below = ArrayList<Match>()
        for (contact in contacts) {
            val index = top.indexOfFirst { sameNumber(it.number, contact.number) }
            if (index >= 0) {
                if (top[index].name.isEmpty()) top[index] = top[index].copy(name = contact.name)
            } else {
                below.add(contact)
            }
        }
        return top + below
    }

    private val T9 = mapOf(
        'a' to '2', 'b' to '2', 'c' to '2', 'd' to '3', 'e' to '3', 'f' to '3',
        'g' to '4', 'h' to '4', 'i' to '4', 'j' to '5', 'k' to '5', 'l' to '5',
        'm' to '6', 'n' to '6', 'o' to '6', 'p' to '7', 'q' to '7', 'r' to '7', 's' to '7',
        't' to '8', 'u' to '8', 'v' to '8', 'w' to '9', 'x' to '9', 'y' to '9', 'z' to '9'
    )

    @AnyThread
    fun normalize(text: String): String {
        val decomposed = Normalizer.normalize(text, Normalizer.Form.NFD)
        return decomposed.replace(Regex("\\p{Mn}+"), "").lowercase(Locale.ROOT)
    }

    @AnyThread
    private fun t9(word: String): String {
        val out = StringBuilder()
        for (c in word) {
            if (c.isDigit()) out.append(c) else T9[c]?.let { out.append(it) }
        }
        return out.toString()
    }

    // What to dial for this contact: its extension / SIP user when it has one, its first phone number otherwise
    @WorkerThread
    private fun numberOf(friend: Friend): String {
        for (address in friend.addresses) {
            val user = address.username
            if (!user.isNullOrEmpty()) return user
        }
        return friend.phoneNumbers.firstOrNull { it.isNotBlank() }.orEmpty()
    }

    @WorkerThread
    fun search(core: Core, query: String): List<Match> {
        val q = query.trim()
        if (q.isEmpty()) return emptyList()
        val byText = q.any { it.isLetter() }
        val text = normalize(q)
        val digits = q.filter { it.isDigit() }
        if (!byText && digits.isEmpty()) return emptyList()

        val first = ArrayList<Match>() // name (or one of its words) starts with what was typed
        val others = ArrayList<Match>()
        val seen = HashSet<String>()
        for (list in core.friendsLists) {
            for (friend in list.friends) {
                val name = friend.name.orEmpty().trim()
                if (name.isEmpty()) continue
                val number = numberOf(friend)
                if (number.isEmpty()) continue
                val normalizedName = normalize(name)
                val words = normalizedName.split(Regex("[^\\p{L}\\p{N}]+")).filter { it.isNotEmpty() }
                var starts = false
                var matches = false
                if (byText) {
                    starts = normalizedName.startsWith(text) || words.any { it.startsWith(text) }
                    matches = starts || normalizedName.contains(text)
                } else {
                    starts = t9(normalizedName.replace(" ", "")).startsWith(digits) ||
                        words.any { t9(it).startsWith(digits) }
                    matches = starts || numberMatches(friend, digits)
                }
                if (!matches) continue
                val match = Match(name, LinphoneDisplay.number(number))
                if (!seen.add("${match.name}|${match.number}")) continue
                if (starts) first.add(match) else others.add(match)
            }
        }
        val comparator = compareBy<Match> { normalize(it.name) }
        return (first.sortedWith(comparator) + others.sortedWith(comparator)).take(MAX_RESULTS)
    }

    @WorkerThread
    private fun numberMatches(friend: Friend, digits: String): Boolean {
        for (address in friend.addresses) {
            val user = address.username ?: continue
            if (user.filter { it.isDigit() }.contains(digits)) return true
        }
        for (phone in friend.phoneNumbers) {
            if (phone.filter { it.isDigit() }.contains(digits)) return true
        }
        return false
    }

    // Phone numbers are dialed without formatting; extensions as they are ("928_app" never shown)
    private object LinphoneDisplay {
        fun number(raw: String): String {
            val trimmed = raw.trim()
            val plain = trimmed.filter { it.isDigit() || it == '+' || it == '*' || it == '#' }
            val looksLikePhone = trimmed.any { it == ' ' || it == '-' || it == '(' || it == ')' || it == '.' }
            return if (looksLikePhone && plain.isNotEmpty()) plain else org.linphone.utils.LinphoneUtils.abratelExtensionOnly(trimmed)
        }
    }
}
