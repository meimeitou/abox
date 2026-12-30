package com.example.abox

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Process
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import kotlin.concurrent.thread
import org.json.JSONArray
import org.json.JSONObject

class ShareInbox(private val activity: Activity, private val bridge: MethodChannel) {
    private val root = File(activity.noBackupFilesDir, "ShareQueue")
    init {
        bridge.setMethodCallHandler { call, result ->
            when (call.method) {
                "root" -> result.success(root.path)
                "progress" -> {
                    val job = call.arguments as? Map<*, *>
                    val requested = PeerService.update(activity, job = job)
                    if (job?.get("active") != true) result.success(true)
                    else PeerService.confirmStart(requested) { result.success(it) }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION")
    fun accept(intent: Intent?) {
        if (intent == null || intent.action !in listOf(Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE)) return
        val folder = File(root, UUID.randomUUID().toString())
        thread(name = "abox-share") {
            try {
                val uris = linkedSetOf<Uri>()
                if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.addAll(it) }
                } else {
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { uris.add(it) }
                }
                var text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
                intent.clipData?.let { clip ->
                    require(clip.itemCount <= 20)
                    for (i in 0 until clip.itemCount) {
                        val item = clip.getItemAt(i)
                        item.uri?.let { uris.add(it) }
                        if (text == null) text = item.text?.toString()
                    }
                }
                require(uris.size <= 20 && folder.mkdirs())
                val rows = JSONArray()
                val resolver = activity.contentResolver
                for (uri in uris) {
                    // Only consume explicitly granted streams, never paths from the sender.
                    require(uri.scheme == "content" &&
                        activity.checkUriPermission(uri, Process.myPid(), Process.myUid(),
                            Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED)
                    val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    } ?: "shared-file"
                    val token = UUID.randomUUID().toString().replace("-", "")
                    resolver.openInputStream(uri)!!.use { input ->
                        File(folder, token).outputStream().use { output ->
                            val buffer = ByteArray(131072)
                            var total = 0L
                            while (true) {
                                val n = input.read(buffer)
                                if (n < 0) break
                                total += n
                                require(total <= 16L * 1024 * 1024 * 1024)
                                output.write(buffer, 0, n)
                            }
                        }
                    }
                    rows.put(JSONObject().put("name", name).put("token", token))
                }
                if (uris.isEmpty()) {
                    val value = requireNotNull(text)
                    require(value.isNotBlank() && value.toByteArray().size <= 65536)
                    rows.put(JSONObject().put("text", value))
                }
                val temp = File(folder, "manifest.tmp")
                temp.writeText(rows.toString())
                check(temp.renameTo(File(folder,"manifest.json")))
                activity.runOnUiThread { bridge.invokeMethod("ready", null) }
            } catch (_: Exception) {
                folder.deleteRecursively()
                activity.runOnUiThread {
                    bridge.invokeMethod("shareReadFailed", null)
                }
            }
        }
    }
}
