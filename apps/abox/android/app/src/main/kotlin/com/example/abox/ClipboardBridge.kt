package com.example.abox

import android.app.Activity
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.os.Build
import android.os.PowerManager
import io.flutter.plugin.common.MethodChannel

// Only invoked on the Android main thread. Do not read clipboard data in
// a change listener, while showing the notification, or on app resume.
class ClipboardBridge(private val activity: Activity) {
    private val clipboard = activity.getSystemService(ClipboardManager::class.java)
    private val notices = activity.getSystemService(NotificationManager::class.java)
    private val channel = "clipboard_requests"
    private val notice = 8219
    private var generation = 0L
    private val changed = ClipboardManager.OnPrimaryClipChangedListener { generation++ }

    init {
        clipboard.addPrimaryClipChangedListener(changed)
    }

    fun focusLost() { generation++ }

    private fun locked() =
        activity.getSystemService(KeyguardManager::class.java).isKeyguardLocked ||
            !activity.getSystemService(PowerManager::class.java).isInteractive

    private fun ready() = !locked() && activity.hasWindowFocus()

    private fun read(): Map<String, String> {
        if (!ready()) return mapOf("status" to "locked")
        val clip = clipboard.primaryClip ?: return mapOf("status" to "empty")
        if (Build.VERSION.SDK_INT >= 24 &&
            clip.description.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true
        ) return mapOf("status" to "sensitive")
        if (clip.itemCount != 1) return mapOf("status" to "empty")
        val value = clip.getItemAt(0).text?.toString()
        if (value.isNullOrEmpty()) return mapOf("status" to "empty")
        if (value.toByteArray().size > 65536) return mapOf("status" to "large")
        if (!ready()) return mapOf("status" to "locked")
        return mapOf("status" to "text", "text" to value)
    }

    private fun notifyUser(): Boolean {
        if (Build.VERSION.SDK_INT < 26 || !notices.areNotificationsEnabled()) return false
        notices.createNotificationChannel(
            NotificationChannel(channel, "剪贴板请求", NotificationManager.IMPORTANCE_DEFAULT)
        )
        val open = Intent(activity, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        val action = PendingIntent.getActivity(activity, notice, open, PendingIntent.FLAG_IMMUTABLE)
        notices.notify(notice, Notification.Builder(activity, channel)
            .setSmallIcon(R.drawable.ic_clip)
            .setContentTitle("ABox · 有设备请求剪贴板")
            .setContentText("打开 ABox 确认或拒绝")
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setTimeoutAfter(30000)
            .setContentIntent(action)
            .setAutoCancel(true).build())
        return true
    }

    fun configure(engine: io.flutter.embedding.engine.FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "abox/clipboard")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "state" -> result.success(mapOf(
                            "ready" to ready(), "locked" to locked(), "version" to generation
                        ))
                        "read" -> result.success(read())
                        "write" -> {
                            val text = call.argument<String>("text").orEmpty()
                            if (!ready() || call.argument<Number>("version")?.toLong() != generation ||
                                text.isEmpty() || text.toByteArray().size > 65536
                            ) result.success(false)
                            else {
                                clipboard.setPrimaryClip(ClipData.newPlainText("ABox", text))
                                // Verify our own new value before reporting completion.
                                result.success(ready() && clipboard.primaryClip?.getItemAt(0)?.text?.toString() == text)
                            }
                        }
                        "background" -> {
                            if (call.arguments != true) {
                                PeerService.update(activity, keep = false)
                                result.success(false)
                            } else if (Build.VERSION.SDK_INT >= 26 && ready() && notices.areNotificationsEnabled()) {
                                PeerService.confirmStart(PeerService.update(activity, keep = true)) { result.success(it) }
                            } else result.success(false)
                        }
                        "notify" -> result.success(notifyUser())
                        "dismiss" -> { notices.cancel(notice); result.success(null) }
                        "permission" -> {
                            if (Build.VERSION.SDK_INT >= 33 && !notices.areNotificationsEnabled()) {
                                activity.requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), notice)
                            }
                            result.success(notices.areNotificationsEnabled())
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("clipboard", "系统剪贴板暂不可用", null)
                }
            }
    }

    fun dispose() {
        if (!activity.isChangingConfigurations) PeerService.update(activity, keep = false)
        clipboard.removePrimaryClipChangedListener(changed)
        notices.cancel(notice)
    }
}
