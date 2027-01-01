package com.compsaan.madar.admin

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.app.NotificationManagerCompat
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage

class AdminMessagingService : FirebaseMessagingService() {

    override fun onNewToken(token: String) {
        getSharedPreferences("madar_admin_store", Context.MODE_PRIVATE)
            .edit().putString("push_token", token).apply()
    }

    override fun onMessageReceived(message: RemoteMessage) {
        // Exactly once: ignore a redelivered notification_id.
        val notificationId = message.data["notification_id"] ?: message.messageId ?: ""
        if (notificationId.isNotEmpty()) {
            val prefs = getSharedPreferences("madar_admin_store", Context.MODE_PRIVATE)
            val seen = prefs.getStringSet("seen_notification_ids", emptySet()) ?: emptySet()
            if (seen.contains(notificationId)) return
            prefs.edit().putStringSet(
                "seen_notification_ids",
                (seen + notificationId).toList().takeLast(200).toSet()
            ).apply()
        }
        val title = message.notification?.title ?: message.data["title"] ?: "إدارة Madar"
        val body = message.notification?.body ?: message.data["body"] ?: ""
        ensureChannel(this)
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_OPEN_REQUESTS, true)
            putExtra("link", message.data["link"] ?: "admin-requests")
        }
        val pending = PendingIntent.getActivity(
            this, 0, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_madar)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(pending)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .build()
        try {
            NotificationManagerCompat.from(this)
                .notify((System.currentTimeMillis() % Int.MAX_VALUE).toInt(), notification)
        } catch (e: SecurityException) { /* permission not granted yet */ }
    }

    companion object {

        const val CHANNEL_ID = "madar_admin_notifications"
        const val EXTRA_OPEN_REQUESTS = "madar_open_requests"

        fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java)
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "إدارة Madar", NotificationManager.IMPORTANCE_HIGH)
            )
        }
    }
}
