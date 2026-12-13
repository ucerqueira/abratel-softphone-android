package org.linphone.abratel

import androidx.annotation.WorkerThread
import org.linphone.LinphoneApplication.Companion.coreContext
import org.linphone.LinphoneApplication.Companion.corePreferences
import org.linphone.contacts.ContactLoader.Companion.LINPHONE_ADDRESS_BOOK_FRIEND_LIST
import org.linphone.contacts.ContactLoader.Companion.NATIVE_ADDRESS_BOOK_FRIEND_LIST
import org.linphone.core.Core
import org.linphone.core.FriendList
import org.linphone.core.tools.Log

// Abratel: export / import of the app's own contacts (the ones created in the app, stored in the app database)
// as a vCard (.vcf) file. Never the phone's address book (it has its own export), nor the company contacts
// (they come from the portal). The file itself is chosen by the user in the system file picker.
object AbratelContactsVcard {
    private const val TAG = "[Abratel Contacts vCard]"

    const val MAX_IMPORT_CHARS = 5 * 1024 * 1024

    class Export(val count: Int, val vcards: String)

    @WorkerThread
    private fun isAppList(list: FriendList): Boolean {
        val name = list.displayName.orEmpty()
        return list.type == FriendList.Type.Default && list.isDatabaseStorageEnabled &&
            name != NATIVE_ADDRESS_BOOK_FRIEND_LIST && name != AbratelCompanyContacts.FRIEND_LIST_NAME
    }

    @WorkerThread
    fun export(core: Core): Export {
        val text = StringBuilder()
        var count = 0
        for (list in core.friendsLists) {
            if (!isAppList(list)) continue
            for (friend in list.friends) {
                if (AbratelCompanyContacts.isCompanyFriend(friend)) continue
                val vcard = friend.dumpVcard()
                if (vcard.isNullOrEmpty()) continue
                text.append(vcard.trim()).append("\r\n")
                count += 1
            }
        }
        Log.i("$TAG [$count] contacts exported")
        return Export(count, text.toString())
    }

    // Number of contacts imported, -1 when the file isn't a vCard the SDK can read
    @WorkerThread
    fun import(core: Core, vcards: String): Int {
        if (!vcards.contains("BEGIN:VCARD", ignoreCase = true)) return -1
        val name = corePreferences.friendListInWhichStoreNewlyCreatedFriends
        var list = core.getFriendListByName(name) ?: core.getFriendListByName(LINPHONE_ADDRESS_BOOK_FRIEND_LIST)
        if (list == null) {
            list = core.createFriendList()
            list.isDatabaseStorageEnabled = true
            list.displayName = LINPHONE_ADDRESS_BOOK_FRIEND_LIST
            core.addFriendList(list)
            Log.i("$TAG Friend list [$LINPHONE_ADDRESS_BOOK_FRIEND_LIST] created")
        }
        val count = list.importFriendsFromVcard4Buffer(vcards)
        Log.i("$TAG [$count] contacts imported")
        if (count > 0) {
            list.updateSubscriptions()
            coreContext.contactsManager.notifyContactsListChanged()
        }
        return count
    }
}
