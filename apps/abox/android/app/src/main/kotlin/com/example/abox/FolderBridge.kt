package com.example.abox

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import io.flutter.plugin.common.MethodCall
import java.io.File
import java.util.UUID

class FolderBridge(private val context: Context, private val root: File) {
    private val resolver = context.contentResolver
    private val grants = context.getSharedPreferences("folderGrants", Context.MODE_PRIVATE)
    private val read = Intent.FLAG_GRANT_READ_URI_PERMISSION

    fun grant(tree: Uri): Boolean {
        val dir = Docs.buildDocumentUriUsingTree(tree, Docs.getTreeDocumentId(tree))
        val name = resolver.query(dir, arrayOf(Doc.COLUMN_DISPLAY_NAME), null, null, null)!!.use {
            check(it.moveToFirst())
            it.getString(0)
        }
        resolver.takePersistableUriPermission(tree, read)
        val id = grants.all.entries.firstOrNull { it.value == tree.toString() }?.key ?: UUID.randomUUID().toString()
        return grants.edit().putString(id, tree.toString()).putString("label:$id", name).commit()
    }

    private data class Child(val id: String, val name: String, val dir: Boolean, val size: Long, val modified: Long = 0)

    private fun children(tree: Uri, parent: String, includeHidden: Boolean = false): List<Child> {
        val uri = Docs.buildChildDocumentsUriUsingTree(tree, parent)
        val columns = arrayOf(Doc.COLUMN_DOCUMENT_ID, Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE, Doc.COLUMN_SIZE, Doc.COLUMN_LAST_MODIFIED)
        val rows = mutableListOf<Child>()
        resolver.query(uri, columns, null, null, null)!!.use {
            while (it.moveToNext()) {
                val name = it.getString(1) ?: continue
                if (!includeHidden && name.startsWith(".")) continue
                check(rows.size < 20000)
                rows.add(Child(it.getString(0), name, it.getString(2) == Doc.MIME_TYPE_DIR,
                    if (it.isNull(3)) -1L else it.getLong(3), if (it.isNull(4)) 0 else it.getLong(4)))
            }
            check(!it.extras.getBoolean(Docs.EXTRA_LOADING))
        }
        return rows
    }

    // One-shot SAF grant, independent of long-lived shared folders.
    fun exportTree(tree: Uri, source: File, name: String) {
        fun save(parent: Uri, file: File, label: String) {
            require(file.canonicalFile == file.absoluteFile && (file.isDirectory || file.isFile))
            val mime = if(file.isDirectory) Doc.MIME_TYPE_DIR else "application/octet-stream"
            val dest = requireNotNull(Docs.createDocument(resolver,parent,mime,label))
            if(file.isDirectory) {
                for(child in requireNotNull(file.listFiles())) save(dest,child,child.name)
            } else {
                requireNotNull(resolver.openOutputStream(dest)).use { output ->
                    file.inputStream().use { it.copyTo(output,131072) }
                }
            }
        }
        save(Docs.buildDocumentUriUsingTree(tree,Docs.getTreeDocumentId(tree)),source,name)
    }

    fun snapshot(tree: Uri, dest: File, token: String): Map<String, Any> {
        val id = Docs.getTreeDocumentId(tree)
        val rootUri = Docs.buildDocumentUriUsingTree(tree, id)
        val name = resolver.query(rootUri, arrayOf(Doc.COLUMN_DISPLAY_NAME), null, null, null)!!.use {
            check(it.moveToFirst())
            it.getString(0)
        }
        val visited = mutableSetOf<String>()
        var size = 0L
        var count = 0
        var entries = 0
        fun copy(parent: String, output: File, depth: Int) {
            check(depth <= 64 && visited.add(parent) && output.mkdir())
            for (child in children(tree, parent, true)) {
                val part = child.name
                require(++entries <= 20000 && depth < 64 && part.isNotBlank() && part != "." && part != ".." &&
                    part.none { it == '/' || it == '\\' || it == ':' || it.isISOControl() })
                val target = File(output, part)
                if (child.dir) copy(child.id, target, depth + 1)
                else {
                    check(target.createNewFile())
                    val uri = Docs.buildDocumentUriUsingTree(tree, child.id)
                    val bytes = requireNotNull(resolver.openInputStream(uri)).use { input ->
                        target.outputStream().use { input.copyTo(it, 131072) }
                    }
                    check(child.size < 0 || child.size == bytes)
                    size += bytes
                    check(size <= (16L shl 30))
                    count++
                }
            }
        }
        copy(id, dest, 0)
        return mapOf("name" to name, "size" to size, "tree" to true, "count" to count, "token" to token)
    }

    // A bounded, metadata-only SAF probe covers providers that omit child notifications.
    // Only traverse the granted tree. The regular full scan remains authoritative.
    fun changes(tree: Uri): Map<String, Pair<Long, Long>> {
        val pending = java.util.ArrayDeque<String>()
        pending.add(Docs.getTreeDocumentId(tree))
        val entries = mutableMapOf<String, Pair<Long, Long>>()
        repeat(12) {
            val parent = pending.poll() ?: return entries
            for (child in children(tree, parent)) {
                if (entries.size >= 2048) return entries
                entries[child.id] = child.size to child.modified
                if (child.dir) pending.add(child.id)
            }
        }
        return entries
    }

    private companion object {
        // Never key content solely on SAF modification times (often rounded to seconds).
        val cache = android.util.LruCache<String, String>(1024)
    }

    private val sync = context.getSharedPreferences("syncGrants", Context.MODE_PRIVATE)
    private val rw = read or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
    fun syncGrant(tree: Uri): Map<String, String> {
        val node = Docs.getTreeDocumentId(tree)
        val name = resolver.query(Docs.buildDocumentUriUsingTree(tree,node),arrayOf(Doc.COLUMN_DISPLAY_NAME),null,null,null)!!.use {
            check(it.moveToFirst()); it.getString(0)
        }
        for (value in sync.all.values) {
            val uri=Uri.parse(value.toString())
            val old=Docs.getTreeDocumentId(uri)+"/"
            check(tree.authority!=uri.authority || !old.startsWith("$node/") && !"$node/".startsWith(old))
        }
        resolver.takePersistableUriPermission(tree,rw)
        val id=UUID.randomUUID().toString()
        check(sync.edit().putString(id,tree.toString()).commit())
        return mapOf("id" to id,"name" to name)
    }

    private fun synchronize(call:MethodCall,id:String):Any {
        val shared=call.argument<Boolean>("shared")==true
        check(!shared || call.method=="syncScan" && !id.startsWith("label:"))
        val tree=Uri.parse(requireNotNull((if(shared) grants else sync).getString(id,null)))
        val metadataOnly=shared && call.argument<Boolean>("metadataOnly")==true
        val keyword=call.argument<String>("keyword").orEmpty()
        if(call.method=="syncForget"){
            check(sync.edit().remove(id).commit())
            runCatching { resolver.releasePersistableUriPermission(tree,if(grants.all.containsValue(tree.toString())) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else rw) }
            return true
        }
        val key=requireNotNull(call.argument<String>("plan"))
        check(key.matches(Regex("[a-f0-9]{32}")))
        val objects=File(root,"sync/$key/objects")
        objects.mkdirs()
        fun safe(s:String)=s.isNotBlank() && !s.startsWith(".") && s.toByteArray().size<=240 &&
            s.none { it=='/' || it=='\\' || it==':' || it.isISOControl() }
        fun uri(node:String)=Docs.buildDocumentUriUsingTree(tree,node)
        fun digest(input:java.io.InputStream,out:java.io.OutputStream?):Pair<String,Long>{
            val digest=java.security.MessageDigest.getInstance("SHA-256")
            var bytes=0L
            run {
                val b=ByteArray(131072)
                while(true){
                    val n=input.read(b)
                    if(n<0)break
                    bytes+=n
                    check(bytes<=(16L shl 30))
                    digest.update(b,0,n)
                    out?.write(b,0,n)
                }
            }
            return digest.digest().joinToString(""){"%02x".format(it)} to bytes
        }
        fun hash(source:Uri,out:java.io.OutputStream?=null)=
            requireNotNull(resolver.openInputStream(source)).use { digest(it,out) }

        fun snapshot(file:Child):Pair<String,Long>{
            val src=uri(file.id)
            if(call.method=="syncScan" && !metadataOnly && file.size>=1048576){
                val descriptor=requireNotNull(resolver.openFileDescriptor(src,"r"))
                android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { input ->
                    fun stamp():String? {
                        if(android.os.Build.VERSION.SDK_INT<27)return null
                        val st=android.system.Os.fstat(input.fd)
                        if(!android.system.OsConstants.S_ISREG(st.st_mode) || st.st_size!=file.size ||
                            st.st_ctim.tv_nsec==0L || st.st_ino==0L) return null
                        return "$key:${file.id}:${st.st_dev}:${st.st_ino}:${st.st_size}:${st.st_ctim.tv_sec}:${st.st_ctim.tv_nsec}:${st.st_mtim.tv_sec}:${st.st_mtim.tv_nsec}"
                    }
                    val tag=stamp()
                    // Coarse/virtual descriptors cannot be trusted for cache hits.
                    // Avoid rewriting an unchanged large file on every safety scan.
                    if(tag==null) return@use
                    val cached=cache.get(tag)
                    if(cached!=null && File(objects,cached).length()==file.size) return cached to file.size
                    val tmp=File.createTempFile(".sync",null,objects)
                    try {
                        val info=tmp.outputStream().use { val pair=digest(input,it); it.fd.sync(); pair }
                        check(info.second==file.size && tag==stamp())
                        val dest=File(objects,info.first)
                        if(!dest.exists())check(tmp.renameTo(dest))
                        cache.put(tag,info.first)
                        return info
                    } finally {tmp.delete()}
                }
            }
            val info=hash(src)
            check(file.size<0 || file.size==info.second)
            val dest=File(objects,info.first)
            if(call.method=="syncScan" && !metadataOnly && !dest.exists()){
                val tmp=File.createTempFile(".sync",null,objects)
                try{
                    check(tmp.outputStream().use { hash(src,it) }==info)
                    check(tmp.renameTo(dest))
                }finally{ tmp.delete() }
            }
            return info
        }
        val start=Docs.getTreeDocumentId(tree)
        if(call.method=="syncScan"){
            val rows=mutableListOf<Map<String,Any>>()
            val visited=mutableSetOf<String>()
            fun visit(parent:String,prefix:String,depth:Int){
                check(depth<=32 && visited.add(parent))
                for(child in children(tree,parent)){
                    if(shared && (!safe(child.name) || !child.dir && !child.name.contains(keyword,ignoreCase=true))) continue
                    check(rows.size<20000 && safe(child.name))
                    val path=prefix+child.name
                    val (h,n)=if(child.dir) "dir" to 0L else snapshot(child)
                    val row=mutableMapOf<String,Any>("path" to path,"hash" to h,"size" to n)
                    if(call.argument<Boolean>("includeModified")==true && child.modified>0)row["modified"]=child.modified
                    rows.add(row)
                    if(child.dir)visit(child.id,"$path/",depth+1)
                }
            }
            visit(start,"",0)
            return rows
        }
        val parts=requireNotNull(call.argument<List<String>>("path"))
        check(parts.size in 1..32 && parts.all(::safe))
        val expected=requireNotNull(call.argument<String>("expected"))
        val next=requireNotNull(call.argument<String>("hash"))
        var parent=start
        fun get(name:String):Child?{
            val matches=children(tree,parent).filter { it.name.equals(name,true) }
            check(matches.size<=1 && (matches.isEmpty()||matches.first().name==name))
            return matches.firstOrNull()
        }
        fun directory(name:String):Child{
            val existing=get(name)
            if(existing!=null){check(existing.dir);return existing}
            requireNotNull(Docs.createDocument(resolver,uri(parent),Doc.MIME_TYPE_DIR,name))
            return requireNotNull(get(name))
        }
        for(part in parts.dropLast(1))parent=directory(part).id
        val name=parts.last()
        if(next=="dir"){ directory(name);return true }
        val nonce=UUID.randomUUID().toString()
        var tmp:Uri?=null
        try {
            if(next.isNotEmpty()){
                check(next.matches(Regex("[a-f0-9]{64}")))
                val target=requireNotNull(Docs.createDocument(resolver,uri(parent),"application/octet-stream",".abox-$nonce"))
                tmp=target
                requireNotNull(resolver.openOutputStream(target)).use { output ->
                    File(objects,next).inputStream().use { it.copyTo(output,131072) }
                }
                check(hash(target).first==next)
            }
            val prior=get(name)
            if(prior==null) check(expected.isEmpty())
            else check(!prior.dir && expected.isNotEmpty() && snapshot(prior).first==expected)
            if(next.isEmpty()){
                check(Docs.deleteDocument(resolver,uri(requireNotNull(prior).id)))
                return true
            }
            val backup=prior?.let { requireNotNull(Docs.renameDocument(resolver,uri(it.id),".abox-old-$nonce")) }
            try{
                val dest=requireNotNull(Docs.renameDocument(resolver,requireNotNull(tmp),name))
                tmp=dest
                check(get(name)?.id==Docs.getDocumentId(dest))
                tmp=null
            }catch(e:Exception){
                if(backup!=null)Docs.renameDocument(resolver,backup,name)
                throw e
            }
            if(backup!=null)Docs.deleteDocument(resolver,backup)
            return true
        }finally{ tmp?.let { runCatching { Docs.deleteDocument(resolver,it) } } }
    }

    fun handle(call: MethodCall): Any {
        if (call.method == "folderRoots") {
            return grants.all.keys.filterNot { it.startsWith("label:") }.map {
                mapOf("id" to it, "name" to grants.getString("label:$it", ""))
            }
        }
        val id = requireNotNull(call.argument<String>("root"))
        if(call.method.startsWith("sync"))return synchronize(call,id)
        val tree = Uri.parse(requireNotNull(grants.getString(id, null)))
        if (call.method == "folderRemove") {
            check(grants.edit().remove(id).remove("label:$id").commit())
            if (!sync.all.containsValue(tree.toString()) && resolver.persistedUriPermissions.any { it.uri == tree && it.isReadPermission }) {
                resolver.releasePersistableUriPermission(tree, read)
            }
            return true
        }
        var node = Child(Docs.getTreeDocumentId(tree), "", true, 0)
        for (part in requireNotNull(call.argument<List<String>>("path"))) {
            check(node.dir && !part.startsWith(".") && !part.contains('/'))
            node = children(tree, node.id).single { it.name == part }
        }
        if (call.method == "folderList") {
            check(node.dir)
            return children(tree, node.id).map { mapOf("name" to it.name, "dir" to it.dir, "size" to it.size) }
        }
        val limit = requireNotNull(call.argument<Number>("limit")).toLong()
        check(!node.dir && node.size <= limit)
        val token = UUID.randomUUID().toString().replace("-", "")
        val file = File(root, "outbox/$token")
        file.parentFile!!.mkdirs()
        try {
            resolver.openInputStream(Docs.buildDocumentUriUsingTree(tree, node.id))!!.use { input ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(131072)
                    var left = limit
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        left -= count
                        check(left >= 0)
                        output.write(buffer, 0, count)
                    }
                }
            }
            return token
        } catch (e: Exception) { file.delete(); throw e }
    }
}
