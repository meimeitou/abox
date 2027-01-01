package com.example.abox

import android.app.Activity
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.wifi.WifiManager
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var clips: ClipboardBridge? = null
    private external fun nativeInit(context: android.content.Context): Boolean
    private var multicast: WifiManager.MulticastLock? = null
    private var networkListener: ConnectivityManager.NetworkCallback? = null
    private var pending: MethodChannel.Result? = null
    private var export: File? = null
    private var capture: File? = null
    private var exportName: String? = null
    private val root get() = File(noBackupFilesDir, "abox/lan")

    private val observers = mutableListOf<android.database.ContentObserver>()
    private var probes: java.util.concurrent.ScheduledExecutorService? = null
    private fun clearObservers() {
        probes?.shutdownNow()
        probes = null
        observers.forEach { contentResolver.unregisterContentObserver(it) }
        observers.clear()
    }

    private var shares: ShareInbox? = null
    private var restored = false

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        restored = savedInstanceState != null
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        shares?.accept(intent)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        shares = ShareInbox(this, MethodChannel(engine.dartExecutor.binaryMessenger, "abox/share"))
        if (!restored && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) shares?.accept(intent)
        clips = ClipboardBridge(this).also { it.configure(engine) }
        val sync = MethodChannel(engine.dartExecutor.binaryMessenger, "abox/sync")
        sync.setMethodCallHandler { call,result ->
            if (call.method == "conditions") {
                val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
                val wifi = cm.getNetworkCapabilities(cm.activeNetwork)
                    ?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI) == true
                val battery = getSystemService(BATTERY_SERVICE) as android.os.BatteryManager
                val level = battery.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY)
                val low = (getSystemService(POWER_SERVICE) as android.os.PowerManager).isPowerSaveMode ||
                    (!battery.isCharging && level in 0..20)
                val hot = android.os.Build.VERSION.SDK_INT >= 29 &&
                    (getSystemService(POWER_SERVICE) as android.os.PowerManager).currentThermalStatus >=
                        android.os.PowerManager.THERMAL_STATUS_SEVERE
                result.success(mapOf("wifi" to wifi, "low" to low, "hot" to hot, "powered" to battery.isCharging))
                return@setMethodCallHandler
            }
            if (call.method != "observe") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            clearObservers()
            val ids = call.arguments as List<*>
            for (id in ids.filterIsInstance<String>()) {
                val raw = getSharedPreferences("syncGrants", MODE_PRIVATE).getString(id,null) ?: continue
                val tree = android.net.Uri.parse(raw)
                val observer = object: android.database.ContentObserver(android.os.Handler(mainLooper)) {
                    override fun onChange(selfChange: Boolean) {
                        sync.invokeMethod("directoryChanged",id)
                    }
                }
                // Some document providers notify on a canonical children URI
                // instead of the tree URI. Subscribe only to the granted root.
                val node=android.provider.DocumentsContract.getTreeDocumentId(tree)
                val children=android.provider.DocumentsContract.buildChildDocumentsUriUsingTree(tree,node)
                val canonical=android.provider.DocumentsContract.buildChildDocumentsUri(tree.authority!!,node)
                for(uri in listOf(tree,children,canonical)) {
                    runCatching { contentResolver.registerContentObserver(uri,true,observer) }
                }
                observers.add(observer)
                // Do not generate periodic network requests for cloud-backed SAF roots.
                if (tree.authority !in setOf("com.android.externalstorage.documents",
                        "com.android.providers.downloads.documents")) continue
                val worker = probes ?: java.util.concurrent.Executors.newSingleThreadScheduledExecutor().also { probes=it }
                var last: Map<String, Pair<Long, Long>>? = null
                val bridge = FolderBridge(applicationContext, root)
                worker.scheduleWithFixedDelay({
                    if(!worker.isShutdown) {
                        runCatching { bridge.changes(tree) }.onSuccess { current ->
                            if(last != null && current != last) runOnUiThread {
                                if(probes === worker) sync.invokeMethod("directoryChanged",id)
                            }
                            last=current
                        }
                    }
                },0,1500,java.util.concurrent.TimeUnit.MILLISECONDS)
            }
            val requested = PeerService.update(this, folders=ids.size)
            if (ids.isEmpty()) result.success(true)
            else PeerService.confirmStart(requested) { result.success(it) }
        }
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "abox/lan")
        val connectivity = applicationContext.getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
        if (android.os.Build.VERSION.SDK_INT >= 24) {
            val listener = object : ConnectivityManager.NetworkCallback() {
                private fun notifyChange() {
                    runOnUiThread { channel.invokeMethod("networkChanged", null) }
                }
                override fun onAvailable(network: Network) = notifyChange()
                override fun onLost(network: Network) = notifyChange()
            }
            connectivity.registerDefaultNetworkCallback(listener)
            networkListener = listener
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "assistantPermission", "assistantNotify", "assistantClear" -> {
                    val n=getSystemService(android.app.NotificationManager::class.java)
                    if (call.method=="assistantPermission") {
                        if (android.os.Build.VERSION.SDK_INT>=33 && !n.areNotificationsEnabled()) {
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),7981)
                        }
                        result.success(n.areNotificationsEnabled())
                    } else if (call.method=="assistantClear") {
                        n.cancel(7981)
                        result.success(true)
                    } else if(android.os.Build.VERSION.SDK_INT<26 || !n.areNotificationsEnabled()) result.success(false)
                    else {
                        val channelId="abox_assistant"
                        n.createNotificationChannel(android.app.NotificationChannel(channelId,"助手消息",android.app.NotificationManager.IMPORTANCE_DEFAULT))
                        val open=android.content.Intent(this,MainActivity::class.java).addFlags(android.content.Intent.FLAG_ACTIVITY_SINGLE_TOP)
                        val action=android.app.PendingIntent.getActivity(this,7981,open,android.app.PendingIntent.FLAG_IMMUTABLE)
                        n.notify(7981,android.app.Notification.Builder(this,channelId)
                            .setSmallIcon(R.drawable.ic_clip).setOnlyAlertOnce(true)
                            .setContentTitle("ABox · 任务动态").setContentText("打开助手消息中心查看最新进度")
                            .setContentIntent(action).setAutoCancel(true).build())
                        result.success(true)
                    }
                }
                "exportTree" -> {
                    val id=call.argument<String>("id").orEmpty()
                    if(pending!=null || !id.matches(Regex("[a-f0-9]{64}"))) {result.success(false);return@setMethodCallHandler}
                    export=File(root,"inbox/$id.tree")
                    exportName=call.argument<String>("name")
                    pending=result
                    try { startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION),7107) }
                    catch(e:Exception){ pending=null;export=null;exportName=null;result.error("folder",null,null) }
                }
                "syncPick","folderPick", "pickFolder" -> {
                    if (pending != null) { result.success(null); return@setMethodCallHandler }
                    pending = result
                    try {
                        startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or (if(call.method=="syncPick") Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)), if(call.method=="syncPick")7108 else if (call.method == "folderPick") 7103 else 7104)
                    } catch (e: Exception) { pending = null; result.error("folder", null, null) }
                }
                "taskPdf" -> thread {
                    if (android.os.Build.VERSION.SDK_INT < 35) {
                        result.error("pdf", "需要 Android 15 或以上版本", null)
                        return@thread
                    }
                    try {
                        val plan = call.argument<String>("plan").orEmpty()
                        val hash = call.argument<String>("hash").orEmpty()
                        require(plan.matches(Regex("[a-f0-9]{32}")) && hash.matches(Regex("[a-f0-9]{64}")))
                        val pdf = File(root, "sync/$plan/objects/$hash")
                        val text = StringBuilder()
                        android.os.ParcelFileDescriptor.open(pdf, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                            android.graphics.pdf.PdfRenderer(fd).use { renderer ->
                                for (i in 0 until minOf(40, renderer.pageCount)) {
                                    if (text.length >= 100000) break
                                    renderer.openPage(i).use { page ->
                                        for (block in page.textContents) {
                                            if (text.length >= 100000) break
                                            text.appendLine(block.text.take(100000 - text.length))
                                        }
                                    }
                                }
                            }
                        }
                        result.success(text.toString())
                    } catch (e: Exception) { result.error("pdf", null, null) }
                }
                "syncForget","syncScan","syncApply","folderRoots", "folderRemove", "folderList", "folderStage" -> thread {
                    try { result.success(FolderBridge(this, root).handle(call)) }
                    catch (e: Exception) { result.error("folder", null, null) }
                }
                "deviceInfo" -> {
                  val battery = getSystemService(BATTERY_SERVICE) as android.os.BatteryManager
                  result.success(mapOf(
                    "freeBytes" to filesDir.usableSpace,
                    "battery" to battery.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY),
                    "powered" to battery.isCharging,
                    "timestamp" to System.currentTimeMillis(),
                    "model" to android.os.Build.MODEL,
                    "platform" to "Android",
                    "system" to android.os.Build.VERSION.RELEASE,
                    "app" to packageManager.getPackageInfo(packageName, 0).versionName
                ))
                }
                "directory" -> {
                    System.loadLibrary("abox_ffi")
                    check(nativeInit(applicationContext))
                    result.success(noBackupFilesDir.absolutePath)
                }
                "multicast" -> {
                    if (call.arguments == true && multicast == null) {
                        val wifi = applicationContext.getSystemService(WIFI_SERVICE) as? WifiManager
                        multicast = wifi?.createMulticastLock("abox-lan")?.apply { acquire() }
                    } else if (call.arguments == false) releaseMulticast()
                    result.success(null)
                }
                "openApp" -> result.success(runCatching {
                    require(call.arguments == "计算器")
                    startActivity(Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_CALCULATOR))
                    true
                }.getOrDefault(false))
                "openLink" -> result.success(runCatching {
                    val url = android.net.Uri.parse(call.arguments as String)
                    require(url.scheme in setOf("https", "http") && !url.host.isNullOrBlank() && url.userInfo == null)
                    startActivity(Intent(Intent.ACTION_VIEW, url).addCategory(Intent.CATEGORY_BROWSABLE))
                    true
                }.getOrDefault(false))
                "openDocument" -> thread {
                    try {
                        val id = requireNotNull(call.argument<String>("id"))
                        val ext = requireNotNull(call.argument<String>("ext"))
                        require(id.matches(Regex("[a-f0-9]{64}")) &&
                            ext in setOf("png","jpg","jpeg","pdf","docx","xlsx","pptx","mp3","mp4","mov","m4a"))
                        val dir = File(cacheDir, "received").apply { mkdirs() }
                        dir.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86400000L }?.forEach { it.delete() }
                        val target = File(dir, "$id.$ext")
                        if (!target.exists()) {
                            val tmp = File.createTempFile("open", ".tmp", dir)
                            try {
                                File(root, "inbox/$id.data").copyTo(tmp, overwrite=true)
                                check(tmp.renameTo(target))
                            } finally { tmp.delete() }
                        }
                        val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.received", target)
                        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, contentResolver.getType(uri))
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        runOnUiThread {
                            try { startActivity(intent); result.success(true) }
                            catch (_: Exception) { result.success(false) }
                        }
                    } catch (_: Exception) { result.success(false) }
                }
                "pasteFiles" -> {
                    val clip = (getSystemService(CLIPBOARD_SERVICE) as android.content.ClipboardManager).primaryClip
                    val urls = if (clip == null) emptyList() else (0 until clip.itemCount).mapNotNull {
                        clip.getItemAt(it).uri?.takeIf { u -> u.scheme == "content" && u.authority != "$packageName.received" }
                    }
                    if (urls.isEmpty()) result.success(null)
                    else if (urls.size > 100) result.error("limit", "一次最多 100 项", null)
                    else thread {
                        try { result.success(stage(urls, false)) }
                        catch (e: Exception) { result.error("clipboard", e.message, null) }
                    }
                }
                "camera" -> {
                    if (pending != null) { result.error("busy", "已有文件选择器", null); return@setMethodCallHandler }
                    try {
                        val dir = File(cacheDir,"camera").apply { mkdirs() }
                        val file = File.createTempFile("abox_", ".jpg", dir)
                        capture = file
                        val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.received", file)
                        val intent = Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE)
                            .putExtra(android.provider.MediaStore.EXTRA_OUTPUT, uri)
                            .addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        pending = result
                        startActivityForResult(intent, 7109)
                    } catch(e: Exception) {
                        capture?.delete()
                        capture = null
                        pending = null
                        result.error("camera",e.message,null)
                    }
                }
                "pick", "pickFiles", "pickPhotos", "export" -> {
                    if (pending != null) {
                        result.error("busy", "文件选择器已打开", null)
                        return@setMethodCallHandler
                    }
                    val pick = call.method != "export"
                    val photos = call.method == "pickPhotos"
                    val photoPicker = photos && android.os.Build.VERSION.SDK_INT >= 33
                    val intent = Intent(when {
                        photoPicker -> android.provider.MediaStore.ACTION_PICK_IMAGES
                        pick -> Intent.ACTION_OPEN_DOCUMENT
                        else -> Intent.ACTION_CREATE_DOCUMENT
                    })
                    if (!photoPicker) intent.addCategory(Intent.CATEGORY_OPENABLE)
                    if (pick) {
                        intent.type = if (photos) "image/*" else "*/*"
                        if (photoPicker) {
                            intent.putExtra(android.provider.MediaStore.EXTRA_PICK_IMAGES_MAX, 100)
                        } else {
                            intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, call.method != "pick")
                        }
                    } else {
                        val id = call.argument<String>("id").orEmpty()
                        require(id.matches(Regex("[a-f0-9]{64}")))
                        export = File(root, "inbox/$id.data")
                        // Some system pickers derive the suffix from the MIME type.
                        val name = call.argument<String>("name").orEmpty()
                        val extension = name.substringAfterLast('.', "").lowercase()
                        intent.type = android.webkit.MimeTypeMap.getSingleton()
                            .getMimeTypeFromExtension(extension) ?: "application/octet-stream"
                        intent.putExtra(Intent.EXTRA_TITLE, name)
                    }
                    pending = result
                    try { startActivityForResult(intent, if (!pick) 7102 else if (call.method == "pick") 7101 else 7105) }
                    catch (e: Exception) {
                        pending = null
                        result.error("picker", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == 7109) {
            val callback = pending
            val file = capture
            pending = null
            capture = null
            if (resultCode != Activity.RESULT_OK || callback == null || file == null) {
                file?.delete()
                callback?.success(null)
                return
            }
            thread {
                try {
                    require(file.length() > 0)
                    val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.received", file)
                    callback.success(stage(listOf(uri), false))
                } catch(e: Exception) { callback.error("camera",e.message,null) }
                finally { file.delete() }
            }
            return
        }
        if (requestCode !in 7101..7105 && requestCode !in 7107..7108) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pending ?: return
        pending = null
        val name = exportName
        exportName=null
        val source = export
        export = null
        val clip = data?.clipData
        val uri = data?.data ?: clip?.getItemAt(0)?.uri
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        thread(name = "abox-file") {
            try {
                if(requestCode==7108){result.success(FolderBridge(this,root).syncGrant(uri))}
                else if(requestCode==7107) {
                    FolderBridge(this,root).exportTree(uri,requireNotNull(source),requireNotNull(name))
                    result.success(true)
                } else if (requestCode == 7103) {
                    result.success(FolderBridge(this, root).grant(uri))
                } else if (requestCode != 7102) {
                    val urls = if (requestCode == 7105 && clip != null) {
                        require(clip.itemCount in 1..100)
                        List(clip.itemCount) { requireNotNull(clip.getItemAt(it).uri) }
                    } else listOf(uri)
                    val rows = stage(urls, requestCode == 7104)
                    result.success(if (requestCode == 7101) rows.first() else rows)
                } else {
                    requireNotNull(source).inputStream().use { input ->
                        requireNotNull(contentResolver.openOutputStream(uri, "wt")).use { output ->
                            input.copyTo(output, 131072)
                        }
                    }
                    result.success(true)
                }
            } catch (e: Exception) { result.error("file", e.message, null) }
        }
    }

    private fun stage(urls: List<android.net.Uri>, folder: Boolean): List<Map<String, Any>> {
        val created = mutableListOf<File>()
        try {
            return urls.map { uri ->
                require(uri.scheme == "content")
                val token = UUID.randomUUID().toString().replace("-", "")
                val file = File(root, "outbox/$token")
                file.parentFile!!.mkdirs()
                created.add(file)
                if (folder) return@map FolderBridge(this, root).snapshot(uri, file, token)
                requireNotNull(contentResolver.openInputStream(uri)).use { input ->
                    file.outputStream().use { output -> input.copyTo(output, 131072) }
                }
                val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "file"
                require(file.length() <= (16L shl 30))
                mapOf("token" to token, "name" to name, "size" to file.length())
            }
        } catch (e: Exception) {
            created.forEach { it.deleteRecursively() }
            throw e
        }
    }

    private fun releaseMulticast() {
        multicast?.release()
        multicast = null
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) clips?.focusLost()
    }

    override fun onDestroy() {
        clearObservers()
        if (!isChangingConfigurations) PeerService.update(this,keep=false,job=null,folders=0)
        clips?.dispose()
        releaseMulticast()
        networkListener?.let {
            (applicationContext.getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager)
                .unregisterNetworkCallback(it)
        }
        super.onDestroy()
    }
}
