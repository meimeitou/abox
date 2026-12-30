package com.example.abox

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder

/** The explicit keep-alive switch and an active transfer share one notification. */
class PeerService : Service() {
    companion object {
        private var folderCount = 0
        private var manual = false
        private var progress: Map<*, *>? = null
        private var current: PeerService? = null

        // All transitions run on the platform main looper. startForegroundService
        // only acknowledges dispatch; report success after startForeground.
        private val main = android.os.Handler(android.os.Looper.getMainLooper())
        private val waiters = mutableSetOf<(Boolean) -> Unit>()
        private var starting = false
        private val timeout = Runnable { settle(false) }
        private fun settle(ok: Boolean) {
            main.removeCallbacks(timeout)
            starting = false
            val replies = waiters.toList()
            waiters.clear()
            replies.forEach { it(ok) }
        }

        fun confirmStart(requested: Boolean, reply: (Boolean) -> Unit) {
            if (requested && starting) waiters.add(reply)
            else reply(requested && current != null)
        }

        fun update(activity: Activity, keep: Boolean = manual, job: Map<*, *>? = progress, folders: Int = folderCount): Boolean {
            if (Build.VERSION.SDK_INT < 26) return false
            val intent = Intent(activity, PeerService::class.java)
            folderCount = folders
            manual = keep
            progress = job?.takeIf { it["active"] == true }
            if (!manual && progress == null && folderCount == 0) {
                settle(false)
                activity.stopService(intent)
                current = null
                return false
            }
            // Notification permission is requested explicitly from settings.
            if (starting) return true
            return try {
                current?.let {
                    it.refresh()
                    return true
                }
                if (activity.startForegroundService(intent) == null) return false
                starting = true
                main.postDelayed(timeout, 4500)
                true
            } catch (_: IllegalStateException) {
                false
            } catch (_: SecurityException) {
                false
            }
        }
    }

    override fun onDestroy() {
        if (current === this) current = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (Build.VERSION.SDK_INT < 26) {
            stopSelf()
            return START_NOT_STICKY
        }
        try {
            refresh()
            if (!manual && progress == null && folderCount == 0) {
                settle(false)
                stopSelf(startId)
            } else {
                current = this
                settle(true)
            }
        } catch (_: SecurityException) {
            settle(false)
            stopSelf(startId)
        } catch (_: IllegalStateException) {
            settle(false)
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    @android.annotation.TargetApi(26)
    private fun refresh() {
        val job = progress
        val percent = (job?.get("percent") as? Number)?.toInt()?.coerceIn(0, 100) ?: 0
        val channel = "peer_connection"
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, "设备连接", NotificationManager.IMPORTANCE_LOW)
        )
        val open = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val action = PendingIntent.getActivity(this, 8220, open, PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, channel)
            .setSmallIcon(R.drawable.ic_clip)
            .setContentTitle(when { job != null -> "ABox · 文件传输 $percent%"; folderCount > 0 -> "ABox · 文件夹同步 $folderCount 项"; else -> "ABox · 保持设备连接" })
            .setContentText(job?.get("label") as? String ?: "点击返回，关闭设备连接即可停止")
            .setProgress(if (job == null) 0 else 100, percent, false)
            .setOnlyAlertOnce(true)
            .setContentIntent(action)
            .setOngoing(true)
            .build()
        startForeground(8220, notification)
    }
}
