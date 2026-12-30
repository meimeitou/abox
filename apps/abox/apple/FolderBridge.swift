#if os(macOS)
import Cocoa
import IOKit.ps
import CoreServices
import FlutterMacOS
#else
import UIKit
import Flutter
#endif

import CryptoKit
import PDFKit
import Network

enum FolderBridge {
  private static let key = "abox.folderBookmarks"
  private static var grants: [String: [String: Any]] {
    get { UserDefaults.standard.dictionary(forKey: key) as? [String: [String: Any]] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: key) }
  }
  private static var failure: FlutterError {
    FlutterError(code: "scope", message: "目录不可访问，请重新授权", details: nil)
  }

  // Create directory entries explicitly so empty folders survive staging.
  static func stage(_ urls: [URL], in dir: URL) throws -> [[String: Any]] {
    let fm = FileManager.default
    guard (1...100).contains(urls.count) else { throw CocoaError(.fileReadTooLarge) }
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var created = [URL]()
    do {
      return try urls.map { source in
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let dest = dir.appendingPathComponent(token)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        func isFolder(_ url: URL) throws -> Bool {
          let info = try url.resourceValues(forKeys: keys)
          guard info.isSymbolicLink != true, info.isDirectory == true || info.isRegularFile == true,
                !url.lastPathComponent.contains("\\"), !url.lastPathComponent.contains(":")
          else { throw CocoaError(.fileReadUnsupportedScheme) }
          return info.isDirectory == true
        }
        let folder = try isFolder(source)
        created.append(dest)
        if folder {
          guard !dir.standardizedFileURL.path.hasPrefix(source.standardizedFileURL.path + "/")
          else { throw CocoaError(.fileReadUnsupportedScheme) }
          try fm.createDirectory(at: dest, withIntermediateDirectories: false)
          var size = 0, count = 0, entries = 0
          var failure: Error?
          guard let walk = fm.enumerator(at: source, includingPropertiesForKeys: Array(keys),
              errorHandler: { _, error in failure = error; return false })
          else { throw CocoaError(.fileReadNoPermission) }
          for case let child as URL in walk {
            let directory = try isFolder(child)
            entries += 1
            guard entries <= 20000 else { throw CocoaError(.fileReadTooLarge) }
            if !directory {
              count += 1
              size += try child.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
              guard size <= 16 << 30 else { throw CocoaError(.fileReadTooLarge) }
            }
            let relative = child.pathComponents.dropFirst(source.pathComponents.count)
            guard !relative.isEmpty, relative.count <= 64,
                  relative.allSatisfy({ $0 != "." && $0 != ".." }) else { throw CocoaError(.fileReadInvalidFileName) }
            let target = dest.appendingPathComponent(relative.joined(separator: "/"))
            if directory { try fm.createDirectory(at: target, withIntermediateDirectories: false) }
            else { try fm.copyItem(at: child, to: target) }
          }
          if let failure { throw failure }
          return ["token": token, "size": size, "name": source.lastPathComponent,
                            "tree": true, "count": count]
        }
        try fm.copyItem(at: source, to: dest)
        let info = try dest.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 16 << 30
        else { throw CocoaError(.fileReadTooLarge) }
        return ["token": token, "size": size, "name": source.lastPathComponent]
      }
    } catch {
      for dest in created { try? fm.removeItem(at: dest) }
      throw error
    }
  }

  static func grant(_ url: URL) -> Any {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      #if os(macOS)
      let options: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
      #else
      let options: URL.BookmarkCreationOptions = [.minimalBookmark]
      #endif
      let data = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
      var entries = grants
      for (id, entry) in entries {
        if let old = entry["bookmark"] as? Data, (try? resolve(old)) == url { entries.removeValue(forKey: id) }
      }
      entries[UUID().uuidString] = ["bookmark": data, "name": url.lastPathComponent]
      grants = entries
      return true
    } catch { return failure }
  }

  private static func resolve(_ data: Data) throws -> URL {
    #if os(macOS)
    let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
    #else
    let options: URL.BookmarkResolutionOptions = []
    #endif
    var stale = false
    return try URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
  }

  // Sync grants are never returned by folderRoots or accepted by folderStage.
  private static let syncKey = "abox.sync.bookmarks"
  private static var syncGrants: [String: Data] {
    get { UserDefaults.standard.dictionary(forKey: syncKey) as? [String: Data] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: syncKey) }
  }

  // Watch only separately authorized sync roots. Events are hints; an
  // authoritative scan still validates paths, bytes and conflicts.
  private final class Watch {
    let url: URL
    let scoped: Bool
    let changed: () -> Void
    #if os(macOS)
    var stream: FSEventStreamRef?
    #else
    var sources = [DispatchSourceFileSystemObject]()
    #endif
    init(_ url: URL, _ changed: @escaping () -> Void) {
      self.url = url
      self.changed = changed
      scoped = url.startAccessingSecurityScopedResource()
      #if os(macOS)
      var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                          retain: nil, release: nil, copyDescription: nil)
      let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
      stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
        if let info { Unmanaged<Watch>.fromOpaque(info).takeUnretainedValue().changed() }
      }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.15, flags)
      if let stream {
        FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
        FSEventStreamStart(stream)
      }
      #else
      // Re-arm after scans (providers can replace an inode). Bound descriptor
      // use; the periodic pass covers provider URLs without vnode events.
      arm()
      #endif
    }
    #if !os(macOS)
    func arm() {
      sources.forEach { $0.cancel() }
      sources.removeAll()
      addChild(open(url.path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC))
    }
    func addChild(_ fd: Int32) {
      guard fd >= 0 else { return }
      guard sources.count < 96 else { close(fd); return }
      let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
          eventMask: [.write,.rename,.delete,.extend,.attrib,.revoke], queue: .main)
      src.setEventHandler { [weak self] in self?.changed() }
      src.setCancelHandler { close(fd) }
      src.resume()
      sources.append(src)
    }
    #endif
    deinit {
      #if os(macOS)
      if let stream {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
      }
      #else
      sources.forEach { $0.cancel() }
      #endif
      if scoped {url.stopAccessingSecurityScopedResource()}
    }
  }
  private static weak var pathChannel: FlutterMethodChannel?
  static func watchNetwork(_ channel: FlutterMethodChannel) {
    pathChannel = channel
    _ = network
  }
  private static let network: NWPathMonitor = {
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { _ in
      pathChannel?.invokeMethod("networkChanged", arguments: nil)
    }
    monitor.start(queue: .main)
    return monitor
  }()
  static func conditions() -> [String:Bool] {
    let path = network.currentPath
    var low = false
    var powered = false
    #if os(macOS)
    if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
       let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
      powered = (source as String) == "AC Power"
    }
    if #available(macOS 12.0,*) {low = ProcessInfo.processInfo.isLowPowerModeEnabled}
    #else
    let device = UIDevice.current
    let previous = device.isBatteryMonitoringEnabled
    device.isBatteryMonitoringEnabled = true
    powered = device.batteryState == .charging || device.batteryState == .full
    low = ProcessInfo.processInfo.isLowPowerModeEnabled ||
      (device.batteryState == .unplugged && device.batteryLevel >= 0 && device.batteryLevel <= 0.2)
    device.isBatteryMonitoringEnabled = previous
    #endif
    return ["wifi":path.status == .satisfied && path.usesInterfaceType(.wifi),"low":low,"powered":powered]
  }
  private static var watchers = [String:Watch]()
  static func observe(_ ids:[String], channel:FlutterMethodChannel) {
    watchers = watchers.filter { ids.contains($0.key) }
    for id in ids where watchers[id] == nil {
      guard let data=syncGrants[id],let url=try? resolve(data) else { continue }
      watchers[id]=Watch(url) { channel.invokeMethod("directoryChanged",arguments:id) }
    }
  }
  static func syncGrant(_ url: URL) -> Any {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      #if os(macOS)
      let options: URL.BookmarkCreationOptions = [.withSecurityScope]
      #else
      let options: URL.BookmarkCreationOptions = [.minimalBookmark]
      #endif
      let id = UUID().uuidString
      let path = url.standardizedFileURL.path + "/"
      for b in syncGrants.values {
        if let prior = try? resolve(b) {
          let old = prior.standardizedFileURL.path + "/"
          guard !old.hasPrefix(path), !path.hasPrefix(old) else { return failure }
        }
      }
      syncGrants[id] = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
      return ["id":id,"name":url.lastPathComponent]
    } catch { return failure }
  }

  // Avoid hashing unchanged multi-GiB files on every safety scan. Cache
  // only within a plan and process. A replacement or in-place write changes
  // the inode or ctime even when a provider restores the old mtime.
  private static let digests: NSCache<NSString, NSString> = {
    let cache=NSCache<NSString, NSString>()
    cache.countLimit=16384
    return cache
  }()
  private static func synchronize(_ url: URL, _ args: [String:Any], _ root: URL, _ scan: Bool) throws -> Any {
    let invalid = CocoaError(.fileReadNoPermission)
    let fm = FileManager.default
    func hex(_ s:String,_ n:Int) -> Bool {
      s.utf8.count == n && s.allSatisfy { $0.isHexDigit }
    }
    guard let key = args["plan"] as? String, hex(key,32),
      !(root.standardizedFileURL.path + "/").hasPrefix(url.standardizedFileURL.path + "/"),
      !(url.standardizedFileURL.path + "/").hasPrefix(root.standardizedFileURL.path + "/") else { throw invalid }
    let metadataOnly = scan && args["shared"] as? Bool == true && args["metadataOnly"] as? Bool == true
    let keyword = args["keyword"] as? String ?? ""
    let objects = root.appendingPathComponent("sync/\(key)/objects")
    try fm.createDirectory(at: objects,withIntermediateDirectories:true)
    let flags = O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC
    let fd = open(url.path,flags | O_DIRECTORY)
    guard fd >= 0 else { throw invalid }
    defer { close(fd) }
    func safe(_ s:String)->Bool {
      !s.isEmpty && !s.hasPrefix(".") && s.utf8.count <= 240 && !s.contains("/") && !s.contains("\\") && !s.contains(":") && !s.contains("\0")
    }
    func digest(_ input:Int32, _ output:FileHandle? = nil) throws -> String {
      let file = FileHandle(fileDescriptor:input,closeOnDealloc:false)
      var hash = SHA256()
      // FileHandle bridges through Foundation. Drain temporary buffers per
      // chunk instead of retaining the whole directory until the scan ends.
      while true {
        let more = try autoreleasepool { () throws -> Bool in
          guard let bytes = try file.read(upToCount:131072), !bytes.isEmpty else { return false }
          hash.update(data:bytes)
          try output?.write(contentsOf:bytes)
          return true
        }
        if !more { break }
      }
      return hash.finalize().map {String(format:"%02x",$0)}.joined()
    }
    // Clone a pinned descriptor, never a path that may have been swapped.
    // Non-APFS and cross-volume grants fall back to a single copy + hash pass.
    func stage(_ input:Int32,_ parent:Int32,_ name:String,_ large:Bool) throws -> String {
      if large && fclonefileat(input,parent,name,0)==0 {
        let copy=openat(parent,name,flags)
        guard copy>=0 else {throw invalid}
        defer {close(copy)}
        return try digest(copy)
      }
      let dest=openat(parent,name,O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,0o600)
      guard dest>=0 else {throw invalid}
      let out=FileHandle(fileDescriptor:dest,closeOnDealloc:true)
      let hash=try digest(input,out)
      try out.synchronize()
      try out.close()
      return hash
    }
    func snapshot(_ parent:Int32,_ name:String) throws -> (String,Int64) {
      let input = openat(parent,name,flags)
      guard input >= 0 else { throw invalid }
      defer { close(input) }
      var st = stat()
      guard fstat(input,&st)==0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 16 << 30 else { throw invalid }
      func fingerprint(_ info:stat)->NSString {
        "\(key):\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)" as NSString
      }
      let tag=fingerprint(st)
      let cacheable = scan && (args["includeModified"] as? Bool == true || st.st_size >= 1048576) && st.st_ctimespec.tv_nsec != 0
      if cacheable, let cached=digests.object(forKey:tag) as String?,
          fm.fileExists(atPath:objects.appendingPathComponent(cached).path) {
        return (cached,st.st_size)
      }
      let h:String
      if scan && !metadataOnly && st.st_size >= 1048576 {
        let directory=open(objects.path,flags | O_DIRECTORY)
        guard directory>=0 else {throw invalid}
        defer {close(directory)}
        let tmp="."+UUID().uuidString
        defer {unlinkat(directory,tmp,0)}
        h=try stage(input,directory,tmp,true)
        var after=stat()
        guard fstat(input,&after)==0, fingerprint(after)==tag else {throw invalid}
        if renameatx_np(directory,tmp,directory,h,UInt32(RENAME_EXCL)) != 0 && errno != EEXIST {throw invalid}
      } else {
        h=try digest(input)
        let dest=objects.appendingPathComponent(h)
        if scan && !metadataOnly && !fm.fileExists(atPath:dest.path) {
          let tmp=objects.appendingPathComponent("." + UUID().uuidString)
          defer {try? fm.removeItem(at:tmp)}
          guard lseek(input,0,SEEK_SET)==0, fm.createFile(atPath:tmp.path,contents:nil) else {throw invalid}
          let out=try FileHandle(forWritingTo:tmp)
          guard try digest(input,out)==h else {throw invalid}
          try out.synchronize()
          try out.close()
          try fm.moveItem(at:tmp,to:dest)
        }
        var after=stat()
        guard fstat(input,&after)==0, fingerprint(after)==tag else {throw invalid}
      }
      if cacheable {digests.setObject(h as NSString,forKey:tag)}
      return (h,st.st_size)
    }
    if scan {
      var rows = [[String:Any]]()
      #if !os(macOS)
      let grant=args["root"] as? String ?? ""
      DispatchQueue.main.async {watchers[grant]?.arm()}
      #endif
      func visit(_ parent:Int32,_ path:[String]) throws {
        guard path.count<=32, let stream=fdopendir(dup(parent)) else { throw invalid }
        defer { closedir(stream) }
        while true {
          errno = 0
          guard let item=readdir(stream) else { if errno != 0 { throw invalid }; break }
          let name=withUnsafeBytes(of:item.pointee.d_name){String(decoding:$0.prefix(Int(item.pointee.d_namlen)),as:UTF8.self)}
          if name.hasPrefix(".") { continue }
          var st=stat()
          guard safe(name),rows.count<20000,fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW)==0 else { throw invalid }
          #if !os(macOS)
          if rows.count<95 {
            let observed=openat(parent,name,O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
            DispatchQueue.main.async {
              if let watcher=watchers[grant] {watcher.addChild(observed)}
              else if observed>=0 {close(observed)}
            }
          }
          #endif
          let next=path+[name]
          if st.st_mode & S_IFMT == S_IFDIR {
            let child=openat(parent,name,flags | O_DIRECTORY)
            guard child>=0 else { throw invalid }
            defer { close(child) }
            rows.append(["path":next.joined(separator:"/"),"hash":"dir","size":0])
            try visit(child,next)
          } else {
            if args["shared"] as? Bool == true {
              guard st.st_mode & S_IFMT == S_IFREG else { continue }
              if !keyword.isEmpty && !name.lowercased().contains(keyword.lowercased()) { continue }
            }
            let (hash,size)=try snapshot(parent,name)
            var row:[String:Any]=["path":next.joined(separator:"/"),"hash":hash,"size":size]
            if args["includeModified"] as? Bool == true {row["modified"]=Int64(st.st_mtimespec.tv_sec)*1000}
            rows.append(row)
          }
        }
      }
      try visit(fd,[])
      return rows
    }
    guard let parts=args["path"] as? [String],let name=parts.last,parts.count<=32,parts.allSatisfy(safe),
          let expected=args["expected"] as? String,let hash=args["hash"] as? String else { throw invalid }
    var parent=dup(fd)
    guard parent>=0 else { throw invalid }
    defer { close(parent) }
    for part in parts.dropLast(){
      if mkdirat(parent,part,0o700) != 0 && errno != EEXIST { throw invalid }
      let child=openat(parent,part,flags | O_DIRECTORY)
      guard child>=0 else { throw invalid }
      close(parent)
      parent=child
    }
    if hash=="dir" {
      guard mkdirat(parent,name,0o700)==0 else { throw invalid }
      return true
    }
    let tmp=".abox-" + UUID().uuidString
    defer { unlinkat(parent,tmp,0) }
    if !hash.isEmpty {
      guard hex(hash,64) else { throw invalid }
      let src=open(objects.appendingPathComponent(hash).path,flags)
      guard src>=0 else { throw invalid }
      defer { close(src) }
      var info=stat()
      guard fstat(src,&info)==0, info.st_mode & S_IFMT == S_IFREG,
            try stage(src,parent,tmp,info.st_size>=1048576)==hash else { throw invalid }
    }
    if expected.isEmpty {
      guard !hash.isEmpty,renameatx_np(parent,tmp,parent,name,UInt32(RENAME_EXCL))==0 else { throw invalid }
    } else {
      guard try snapshot(parent,name).0 == expected else { throw invalid }
      if hash.isEmpty {
        guard unlinkat(parent,name,0)==0 else { throw invalid }
      } else {
        guard renameat(parent,tmp,parent,name)==0 else { throw invalid }
      }
    }
    return true
  }

  static func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult, _ root: URL) -> Bool {
    if call.method == "deviceInfo" {
      let version = ProcessInfo.processInfo.operatingSystemVersion
      #if os(macOS)
      let platform = "macOS"
      var bytes = [CChar](repeating: 0, count: 128)
      var count = bytes.count
      let model = sysctlbyname("hw.model", &bytes, &count, nil, 0) == 0 ? String(cString: bytes) : "Mac"
      #else
      let platform = "iOS"
      let model = ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] ?? UIDevice.current.model
      #endif
      var data: [String: Any] = ["model": model, "platform": platform,
              "system": "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
              "app": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
              "timestamp": Int64(Date().timeIntervalSince1970 * 1000)]
      let disk = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
      data["freeBytes"] = disk?[.systemFreeSize] as? NSNumber
      #if os(macOS)
      if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
         let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
        for source in sources {
          guard let entry = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
            entry["Type"] as? String == "InternalBattery",
            let current = entry["Current Capacity"] as? Int, let max = entry["Max Capacity"] as? Int, max > 0 else {continue}
          data["battery"] = 100 * current / max
          data["powered"] = (entry["Power Source State"] as? String) == "AC Power"
          break
        }
      }
      #else
      let device = UIDevice.current
      let wasEnabled = device.isBatteryMonitoringEnabled
      device.isBatteryMonitoringEnabled = true
      if device.batteryLevel >= 0 { data["battery"] = Int((100 * device.batteryLevel).rounded()) }
      if device.batteryState != .unknown { data["powered"] = device.batteryState != .unplugged }
      device.isBatteryMonitoringEnabled = wasEnabled
      #endif
      result(data)
      return true
    }
    if call.method == "taskPdf" {
      guard let args = call.arguments as? [String:Any], let id = args["root"] as? String,
            (args["shared"] as? Bool == true ? grants[id]?["bookmark"] != nil : syncGrants[id] != nil), let plan = args["plan"] as? String, let hash = args["hash"] as? String,
            plan.range(of:"^[0-9a-f]{32}$", options:.regularExpression) != nil,
            hash.range(of:"^[0-9a-f]{64}$", options:.regularExpression) != nil else { result(failure); return true }
      DispatchQueue.global(qos:.utility).async {
        var text = ""
        if let doc = PDFDocument(url:root.appendingPathComponent("sync/\(plan)/objects/\(hash)")), !doc.isLocked {
          for index in 0..<min(doc.pageCount, 40) where text.count < 100000 {
            text += String((doc.page(at:index)?.string ?? "").prefix(100000 - text.count)) + "\n"
          }
        }
        let value = text
        DispatchQueue.main.async { result(value) }
      }
      return true
    }
    if ["syncScan","syncApply","syncForget"].contains(call.method){
      guard let args=call.arguments as? [String:Any], let id=args["root"] as? String else { result(failure); return true }
      if call.method=="syncForget" {syncGrants.removeValue(forKey:id);result(true);return true}
      let shared = args["shared"] as? Bool == true
      guard !shared || call.method == "syncScan",
            let data = shared ? (grants[id]?["bookmark"] as? Data) : syncGrants[id] else {result(failure);return true}
      DispatchQueue.global(qos:.utility).async {
        do {
          let url=try resolve(data)
          let scope=url.startAccessingSecurityScopedResource()
          defer {if scope {url.stopAccessingSecurityScopedResource()}}
          let value=try synchronize(url,args,root,call.method=="syncScan")
          DispatchQueue.main.async {result(value)}
        } catch {DispatchQueue.main.async {result(failure)}}
      }
      return true
    }
    guard ["folderRoots", "folderRemove", "folderList", "folderStage"].contains(call.method) else { return false }
    if call.method == "folderRoots" {
      result(grants.map { ["id": $0.key, "name": $0.value["name"] as? String ?? ""] })
      return true
    }
    guard let args = call.arguments as? [String: Any], let id = args["root"] as? String,
          let data = grants[id]?["bookmark"] as? Data else { result(failure); return true }
    if call.method == "folderRemove" { grants.removeValue(forKey: id); result(true); return true }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let url = try resolve(data)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let value = try read(url, args, call.method == "folderStage", root)
        DispatchQueue.main.async { result(value) }
      } catch { DispatchQueue.main.async { result(failure) } }
    }
    return true
  }

  // Walk from a pinned directory descriptor. Never follow links, including during a rename.
  private static func read(_ url: URL, _ args: [String: Any], _ stage: Bool, _ root: URL) throws -> Any {
    let invalid = CocoaError(.fileReadNoPermission)
    let flags = O_NOFOLLOW | O_RDONLY | O_NONBLOCK | O_CLOEXEC
    var fd = open(url.path, flags | O_DIRECTORY)
    guard fd >= 0 else { throw invalid }
    defer { if fd >= 0 { close(fd) } }
    let parts = args["path"] as? [String] ?? []
    for (index, part) in parts.enumerated() {
      guard !part.isEmpty, !part.hasPrefix("."), !part.contains("/"), !part.contains("\0") else { throw invalid }
      let child = openat(fd, part, flags | (stage && index == parts.count - 1 ? 0 : O_DIRECTORY))
      guard child >= 0 else { throw invalid }
      close(fd)
      fd = child
    }
    var info = stat()
    if !stage {
      guard let stream = fdopendir(fd) else { throw invalid }
      let parent = fd
      fd = -1
      defer { closedir(stream) }
      var rows: [[String: Any]] = []
      while let item = readdir(stream) {
        let name = withUnsafeBytes(of: item.pointee.d_name) {
          String(decoding: $0.prefix(Int(item.pointee.d_namlen)), as: UTF8.self)
        }
        guard !name.hasPrefix("."), fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFREG || kind == S_IFDIR else { continue }
        rows.append(["name": name, "dir": kind == S_IFDIR, "size": info.st_size])
        if rows.count > 20000 { throw invalid }
      }
      return rows
    }
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw invalid }
    let limit = (args["limit"] as? NSNumber)?.int64Value ?? 0
    guard info.st_size <= limit else { throw invalid }
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let folder = root.appendingPathComponent("outbox")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(token)
    guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw invalid }
    do {
      let input = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
      let output = try FileHandle(forWritingTo: file)
      var remaining = limit
      while let chunk = try input.read(upToCount: 131072), !chunk.isEmpty {
        remaining -= Int64(chunk.count)
        guard remaining >= 0 else { throw invalid }
        try output.write(contentsOf: chunk)
      }
      try output.close()
      return token
    } catch { try? FileManager.default.removeItem(at: file); throw error }
  }
}
