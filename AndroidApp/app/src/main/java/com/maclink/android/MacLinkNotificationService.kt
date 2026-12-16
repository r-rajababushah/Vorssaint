package com.maclink.android

import android.app.Notification
import android.app.RemoteInput
import android.content.Intent
import android.os.Bundle
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

class MacLinkNotificationService : NotificationListenerService() {

    companion object {
        @Volatile
        var instance: MacLinkNotificationService? = null
    }

    private val replyActions = ConcurrentHashMap<String, Pair<Notification.Action, RemoteInput>>()
    private val allActions = ConcurrentHashMap<String, Array<Notification.Action>>()

    override fun onListenerConnected() {
        super.onListenerConnected()
        instance = this
        syncActiveNotifications()
    }

    override fun onListenerDisconnected() {
        super.onListenerDisconnected()
        if (instance === this) instance = null
    }

    fun syncActiveNotifications() {
        if (!MacLinkClient.isConnected.value) return
        try {
            activeNotifications?.forEach { sbn ->
                forwardNotification(sbn)
            }
        } catch (_: Exception) {}
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        sbn ?: return
        forwardNotification(sbn)
    }

    private fun forwardNotification(sbn: StatusBarNotification) {
        if (sbn.packageName == packageName) return
        if ((sbn.notification.flags and Notification.FLAG_ONGOING_EVENT) != 0) return

        val extras = sbn.notification.extras
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()
            ?: extras.getCharSequence(Notification.EXTRA_TITLE_BIG)?.toString()
            ?: ""

        var text = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
            ?: extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
            ?: ""

        // Handle WhatsApp / MessagingStyle notifications where EXTRA_TEXT may be empty
        if (text.isEmpty()) {
            val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
            if (!lines.isNullOrEmpty()) {
                text = lines.last().toString()
            }
        }

        if (title.isEmpty() && text.isEmpty()) return

        val pm = packageManager
        val appName = try {
            val info = pm.getApplicationInfo(sbn.packageName, 0)
            pm.getApplicationLabel(info).toString()
        } catch (_: Exception) {
            sbn.packageName
        }

        var canReply = false
        val actionsJson = JSONArray()
        val notifActions = sbn.notification.actions
        if (!notifActions.isNullOrEmpty()) {
            allActions[sbn.key] = notifActions
            notifActions.forEachIndexed { index, action ->
                val remoteInputs = action.remoteInputs
                val isReply = !remoteInputs.isNullOrEmpty() && action.actionIntent != null
                if (isReply) {
                    replyActions[sbn.key] = Pair(action, remoteInputs!![0])
                    canReply = true
                }
                val actionTitle = action.title?.toString()?.trim().orEmpty()
                if (actionTitle.isNotEmpty()) {
                    actionsJson.put(JSONObject().apply {
                        put("index", index)
                        put("title", actionTitle)
                        put("isReply", isReply)
                    })
                }
            }
        }

        val payload = JSONObject().apply {
            put("key", sbn.key)
            put("packageName", sbn.packageName)
            put("appName", appName)
            put("title", title)
            put("text", text)
            put("timestamp", sbn.postTime)
            put("canReply", canReply)
            put("actions", actionsJson)
        }
        MacLinkClient.sendJson(PacketType.NOTIFICATION_POST, payload)
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        sbn ?: return
        replyActions.remove(sbn.key)
        allActions.remove(sbn.key)
        val payload = JSONObject().apply {
            put("key", sbn.key)
        }
        MacLinkClient.sendJson(PacketType.NOTIFICATION_REMOVE, payload)
    }

    fun replyToNotification(key: String, replyText: String) {
        val pair = replyActions[key] ?: return
        val (action, remoteInput) = pair
        try {
            val intent = Intent()
            val bundle = Bundle()
            bundle.putCharSequence(remoteInput.resultKey, replyText)
            RemoteInput.addResultsToIntent(arrayOf(remoteInput), intent, bundle)
            action.actionIntent.send(this, 0, intent)
        } catch (_: Exception) {}
    }

    fun triggerAction(key: String, actionIndex: Int) {
        val actions = allActions[key] ?: return
        if (actionIndex < 0 || actionIndex >= actions.size) return
        try {
            actions[actionIndex].actionIntent?.send()
        } catch (_: Exception) {}
    }

    fun dismissNotification(key: String) {
        try {
            cancelNotification(key)
        } catch (_: Exception) {}
    }
}
