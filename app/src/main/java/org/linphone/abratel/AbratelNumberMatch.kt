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

    @WorkerThread
    fun find(core: Core, username: String?): Friend? {
        val user = username.orEmpty().trim()
        if (user.isEmpty()) return null
        val digitsOnly = user.all { it.isDigit() || it == '+' }
        val wanted = if (digitsOnly) keys(user) else emptySet()
        for (list in core.friendsLists) {
            for (friend in list.friends) {
                for (address in friend.addresses) {
                    val other = address.username ?: continue
                    if (other == user) return friend
                    if (wanted.isNotEmpty() && other.all { it.isDigit() || it == '+' } && keys(other).any { it in wanted }) {
                        return friend
                    }
                }
                if (wanted.isEmpty()) continue
                for (number in friend.phoneNumbers) {
                    if (keys(number).any { it in wanted }) return friend
                }
            }
        }
        return null
    }
}
