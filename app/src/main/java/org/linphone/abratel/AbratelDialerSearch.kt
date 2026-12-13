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

    data class Match(val name: String, val number: String)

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
