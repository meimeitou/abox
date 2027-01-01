import Carbon.HIToolbox
import Cocoa
import UniformTypeIdentifiers
import UserNotifications
import ServiceManagement
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  static private(set) var backgroundWork = false
  private var lanChannel: FlutterMethodChannel?
  @objc private func networkDidWake(_ notification: Notification) {
    lanChannel?.invokeMethod("networkChanged", arguments: nil)
  }
  private var syncCount=0
  private var latestTasks=[String:Any]()
  override func performClose(_ sender: Any?) {
    if Self.backgroundWork {orderOut(sender)} else {super.performClose(sender)}
  }
  private var shareBridge: FlutterMethodChannel?
  private let queue = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("ShareQueue")

  private func hover(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let view = contentView else { return [] }
    let point = view.convert(sender.draggingLocation, from: nil)
    shareBridge?.invokeMethod("hover", arguments: [point.x, view.isFlipped ? point.y : view.bounds.height - point.y])
    return .copy
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { hover(sender) }
  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { hover(sender) }
  func draggingExited(_ sender: NSDraggingInfo?) { shareBridge?.invokeMethod("hover", arguments: nil) }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL],
          (1...20).contains(urls.count), let view = contentView else { return false }
    let point = view.convert(sender.draggingLocation, from: nil)
    receiveDrop(urls, x: point.x, y: view.isFlipped ? point.y : view.bounds.height - point.y)
    return true
  }

  func receiveDrop(_ urls: [URL], x: CGFloat, y: CGFloat) {
    NSApp.activate(ignoringOtherApps: true)
    shareBridge?.invokeMethod("dropTarget", arguments: [x, y]) { [weak self] value in
      guard let self, let target = value as? String else { return }
      self.stage(urls, target: target)
    }
  }

  private func stage(_ urls: [URL], target: String) {
      let folder = self.queue.appendingPathComponent(UUID().uuidString)
      DispatchQueue.global(qos: .userInitiated).async {
        let fm = FileManager.default
        do {
          let rows = try FolderBridge.stage(urls, in: folder).map { row -> [String: Any] in
            var value = row
            if !target.isEmpty { value["target"] = target }
            return value
          }
          try JSONSerialization.data(withJSONObject: rows).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
          DispatchQueue.main.async { self.shareBridge?.invokeMethod("ready", arguments: nil) }
        } catch {
          try? fm.removeItem(at: folder)
          DispatchQueue.main.async { self.shareBridge?.invokeMethod("failed", arguments: nil) }
        }
      }
  }

  private var transferItem: NSStatusItem?

  @objc private func manage(_ sender: NSMenuItem) {
    shareBridge?.invokeMethod("manage", arguments: sender.representedObject)
  }

  @objc private func showTransfers() {
    NSApp.activate(ignoringOtherApps: true)
    makeKeyAndOrderFront(nil)
  }

  private func tasks(_ snapshot: [String: Any]) {
    latestTasks=snapshot
    let jobs = snapshot["jobs"] as? [[String: Any]] ?? []
    let active = snapshot["active"] as? Bool == true
    Self.backgroundWork = active || syncCount > 0
    if jobs.isEmpty && !Self.backgroundWork && isVisible {
      if let item = transferItem { NSStatusBar.system.removeStatusItem(item) }
      transferItem = nil
      return
    }
    if transferItem == nil { transferItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
    let percent = snapshot["percent"] as? Int ?? 0
    transferItem?.button?.title = active ? "⇅ \(percent)%" : "⇅ \(jobs.count+syncCount)"
    let menu = NSMenu()
    menu.addItem(withTitle: "打开 ABox", action: #selector(showTransfers), keyEquivalent: "").target = self
    if syncCount>0 {menu.addItem(withTitle:"文件夹同步 · \(syncCount) 项",action:nil,keyEquivalent:"")}
    if active, let label = snapshot["label"] as? String {
      menu.addItem(withTitle: label, action: nil, keyEquivalent: "")
    }
    for job in jobs {
      guard let id = job["id"] as? String, let label = job["label"] as? String,
            let state = job["state"] as? String else { continue }
      menu.addItem(.separator())
      let busy = job["busy"] as? Bool == true
      let status = state == "failed" ? "失败" : state == "paused" ? "暂停" : busy ? "发送中" : "等待"
      menu.addItem(withTitle: status + " · " + label, action: nil, keyEquivalent: "")
      func add(_ title: String, _ next: String) {
        let item = menu.addItem(withTitle: title, action: #selector(manage(_:)), keyEquivalent: "")
        item.representedObject = ["id": id, "from": state, "state": next]
        item.target = self
      }
      if state == "queued" { add("暂停发送", "paused") }
      else if !busy { add("继续发送", "queued") }
      add("取消发送", "removed")
    }
    transferItem?.menu = menu
  }

  private var clipboardBridge: ClipboardBridge?
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown && event.keyCode == kVK_ANSI_V
        && event.modifierFlags.intersection([.shift, .option, .command, .control]) == [.shift, .option]
        && clipboardBridge?.pullLast() == true { return true }
    return super.performKeyEquivalent(with: event)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    minSize = NSSize(width: 960, height: 640)
    let key = "ABoxWorkspace"
    if !setFrameUsingName(key) {
      let visible = (screen ?? NSScreen.main)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
      setContentSize(NSSize(width: min(1440, visible.width - 40), height: min(900, visible.height - 64)))
      center()
    }
    setFrameAutosaveName(key)

    registerForDraggedTypes([.fileURL])
    let share = FlutterMethodChannel(name: "abox/share", binaryMessenger: flutterViewController.engine.binaryMessenger)
    shareBridge = share
    share.setMethodCallHandler { [weak self] call, result in
      if call.method == "pasteFiles", let self, let data = call.arguments as? [String:String],
         let target = data["target"], let label = data["label"] {
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self],
          options: [.urlReadingFileURLsOnly:true]) as? [URL], (1...20).contains(urls.count) else {result(false);return}
        let alert = NSAlert()
        alert.messageText = "将 \(urls.count) 项发送给 \(label)？"
        alert.informativeText = urls.map { $0.lastPathComponent }.joined(separator: "\n")
        alert.addButton(withTitle:"发送")
        alert.addButton(withTitle:"取消")
        alert.beginSheetModal(for:self) { response in
          if response == .alertFirstButtonReturn { self.stage(urls, target:target) }
          result(true)
        }
        return
      }
      if call.method == "workspaceLayout" {
        let defaults = UserDefaults.standard
        if let layout = call.arguments as? [String: Any] {
          defaults.set(layout, forKey: "workspaceLayout")
        }
        result(defaults.dictionary(forKey: "workspaceLayout"))
        return
      }
      if call.method == "progress", let data = call.arguments as? [String: Any] {
        self?.tasks(data); result(self != nil); return
      }
      if call.method == "root" { result(self?.queue.path) } else { result(FlutterMethodNotImplemented) }
    }
    let sync=FlutterMethodChannel(name:"abox/sync",binaryMessenger:flutterViewController.engine.binaryMessenger)
    sync.setMethodCallHandler { [weak self] call, result in
      guard let self else {result(false);return}
      if call.method=="conditions" {result(FolderBridge.conditions());return}
      if call.method=="observe",let roots=call.arguments as? [String] {
        self.syncCount=roots.count
        FolderBridge.observe(roots,channel:sync)
        self.tasks(self.latestTasks)
        result(true)
      } else if #available(macOS 13.0,*),call.method=="login" {
        do {
          if let enable=call.arguments as? Bool {
            if enable {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
          }
          result(SMAppService.mainApp.status == .enabled)
        }catch{result(false)}
      } else {result(false)}
    }
    let channel = FlutterMethodChannel(name: "abox/lan", binaryMessenger: flutterViewController.engine.binaryMessenger)
    lanChannel = channel
    FolderBridge.watchNetwork(channel)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(networkDidWake(_:)), name: NSWorkspace.didWakeNotification, object: nil)
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let root = base.appendingPathComponent("abox/lan")
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      if FolderBridge.handle(call, result, root) { return }
      switch call.method {
      case "assistantPermission":
      UNUserNotificationCenter.current().requestAuthorization(options:[.alert,.sound]) { ok,_ in
        DispatchQueue.main.async { result(ok) }
      }
    case "assistantNotify":
      let center = UNUserNotificationCenter.current()
      let notice = UNMutableNotificationContent()
      notice.title = "ABox · 任务动态"
      notice.body = "打开助手消息中心查看最新进度"
      notice.threadIdentifier = "abox-tasks"
      center.add(UNNotificationRequest(identifier:"abox-tasks",content:notice,trigger:nil)) { error in
        DispatchQueue.main.async { result(error == nil) }
      }
    case "assistantClear":
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers:["abox-tasks"])
      result(true)
    case "folderPick", "syncPick":
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.beginSheetModal(for: self) { response in
          guard response == .OK, let url = panel.url else { result(nil); return }
          result(call.method=="syncPick" ? FolderBridge.syncGrant(url) : FolderBridge.grant(url))
        }
      case "directory": result(base.path)
      case "pasteFiles":
        let board = NSPasteboard.general
        let urls = board.readObjects(forClasses:[NSURL.self], options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        let png = urls.isEmpty ? NSImage(pasteboard:board)?.tiffRepresentation.flatMap { NSBitmapImageRep(data:$0)?.representation(using:.png, properties:[:]) } : nil
        guard !urls.isEmpty || png != nil else { result(nil); return }
        Self.copyFile(result) {
          let dir = root.appendingPathComponent("outbox")
          if let png {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent("图片-" + String(UUID().uuidString.prefix(8)) + ".png")
            defer { try? FileManager.default.removeItem(at: temp) }
            try png.write(to: temp, options: .atomic)
            return try FolderBridge.stage([temp], in: dir)
          }
          guard urls.count <= 100 else { throw CocoaError(.fileReadTooLarge) }
          return try FolderBridge.stage(urls, in: dir)
        }
      case "pick", "pickFiles", "pickPhotos", "pickFolder":
        let panel = NSOpenPanel()
        panel.canChooseDirectories = call.method != "pick"
        panel.canChooseFiles = call.method == "pick" || call.method == "pickFiles"
        panel.allowsMultipleSelection = call.method != "pick"
        if call.method == "pickPhotos" {
          panel.canChooseDirectories = false
          panel.canChooseFiles = true
          if #available(macOS 11.0, *) { panel.allowedContentTypes = [.image] }
        }
        panel.beginSheetModal(for: self) { response in
          guard response == .OK else { result(nil); return }
          let urls = panel.urls
          Self.copyFile(result) {
            let rows = try FolderBridge.stage(urls, in: root.appendingPathComponent("outbox"))
            if call.method == "pick" { return rows[0] }
            return rows
          }
        }
      case "openApp":
        guard call.arguments as? String == "计算器",
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.calculator")
        else { result(false); return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) {
          app, _ in DispatchQueue.main.async { result(app != nil) }
        }
      case "openLink":
        guard let value = call.arguments as? String, let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil, url.user == nil else { result(false); return }
        result(NSWorkspace.shared.open(url))
      case "openDocument":
        guard let args = call.arguments as? [String:String], let id = args["id"],
              id.utf8.count == 64, id.allSatisfy({ $0.isHexDigit }),
              let ext = args["ext"], ["png","jpg","jpeg","pdf","docx","xlsx","pptx","mp3","mp4","mov","m4a"].contains(ext)
              else { result(false); return }
        let source = root.appendingPathComponent("inbox/" + id + ".data")
        DispatchQueue.global(qos: .userInitiated).async {
          do {
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("ABoxReceived")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for old in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) {
              if let date = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate,
                 date.timeIntervalSinceNow < -86400 { try? fm.removeItem(at: old) }
            }
            let url = dir.appendingPathComponent(UUID().uuidString + "." + ext)
            try fm.copyItem(at: source, to: url)
            DispatchQueue.main.async { result(NSWorkspace.shared.open(url)) }
          } catch { DispatchQueue.main.async { result(false) } }
        }
      case "export", "exportTree":
        guard let args = call.arguments as? [String: String], let id = args["id"],
          id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
          let name = args["name"] else { result(nil); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.beginSheetModal(for: self) { response in
          guard response == .OK, let url = panel.url else { result(nil); return }
          Self.copyFile(result) {
            try FileManager.default.copyItem(at: root.appendingPathComponent("inbox/\(id)." + (call.method == "exportTree" ? "tree" : "data")), to: url)
            return true
          }
        }
      default: result(FlutterMethodNotImplemented)
      }
    }
    clipboardBridge = ClipboardBridge(window: self, messenger: flutterViewController.engine.binaryMessenger)
    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  private static func copyFile(_ result: @escaping FlutterResult, _ work: @escaping () throws -> Any) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let value = try work()
        DispatchQueue.main.async { result(value) }
      } catch {
        DispatchQueue.main.async { result(FlutterError(code: "file", message: error.localizedDescription, details: nil)) }
      }
    }
  }
}

// Keep AppKit access on the main thread. The menu lists public peer labels,
// never clipboard contents. Register a single hotkey without monitoring keys.
private final class ClipboardBridge: NSObject {
  private weak var window: NSWindow?
  private let channel: FlutterMethodChannel
  private let board = NSPasteboard.general
  private var item: NSStatusItem?
  private let appMenu = NSMenuItem(title: "剪贴板", action: nil, keyEquivalent: "")
  private var hotKey: EventHotKeyRef?
  private var handler: EventHandlerRef?
  private var screenLocked = false
  private var available: Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return !screenLocked && session["CGSSessionScreenIsLocked"] as? Bool != true
      && session[kCGSessionOnConsoleKey as String] as? Bool == true
  }

  init(window: NSWindow, messenger: FlutterBinaryMessenger) {
    self.window = window
    channel = FlutterMethodChannel(name: "abox/clipboard", binaryMessenger: messenger)
    super.init()
    let center = DistributedNotificationCenter.default()
    for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
      center.addObserver(self, selector: #selector(lockChanged(_:)), name: .init(name), object: nil)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      switch call.method {
      case "state":
        // Device Hub can mirror a simulator copy before its Iroh stream arrives.
        let mirrored = board.types?.contains { $0.rawValue == "com.apple.coredevice.dtpasteboardd.sync" } == true
        result(["ready": available, "locked": !available, "version": board.changeCount, "mirrored": mirrored])
      case "read":
        result(readText())
      case "write":
        guard available, let args = call.arguments as? [String: Any],
              args["version"] as? Int == board.changeCount,
              let text = args["text"] as? String, !text.isEmpty, text.utf8.count <= 65536
        else { result(false); return }
        board.prepareForNewContents(with: .currentHostOnly)
        result(board.setString(text, forType: .string) && board.string(forType: .string)?.utf8.elementsEqual(text.utf8) == true)
      case "menu":
        updateMenu(call.arguments as? [String] ?? [])
        result(nil)
      case "activate":
        showWindow()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  @objc private func lockChanged(_ note: Notification) {
    screenLocked = note.name.rawValue == "com.apple.screenIsLocked"
  }

  private func readText() -> [String: String] {
    guard available else { return ["status": "locked"] }
    if #available(macOS 15.4, *), board.accessBehavior == .alwaysDeny {
      return ["status": "denied"]
    }
    let generation = board.changeCount
    let hidden = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                  "com.agilebits.onepassword", "de.petermaurer.TransientPasteboardType"]
    if board.types?.contains(where: { hidden.contains($0.rawValue) }) == true {
      return ["status": "sensitive"]
    }
    guard let text = board.string(forType: .string), !text.isEmpty else { return ["status":"empty"] }
    guard available, generation == board.changeCount else { return ["status":"failed"] }
    guard text.utf8.count <= 65536 else { return ["status":"large"] }
    return ["status":"text", "text":text]
  }

  private func showWindow() {
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  @objc private func choose(_ sender: NSMenuItem) {
    showWindow()
    channel.invokeMethod("pull", arguments: sender.representedObject as? String)
  }

  @discardableResult
  func pullLast() -> Bool {
    guard item != nil && available else { return false }
    channel.invokeMethod("pull", arguments: nil)
    return true
  }

  private func updateMenu(_ peers: [String]) {
    if peers.isEmpty {
      if let item { NSStatusBar.system.removeStatusItem(item) }
      appMenu.menu?.removeItem(appMenu)
      item = nil
      if let hotKey { UnregisterEventHotKey(hotKey) }
      hotKey = nil
      if let handler { RemoveEventHandler(handler) }
      handler = nil
      return
    }
    if item == nil {
      item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
      item?.button?.title = "ABox"
      registerShortcut()
      NSApp.mainMenu?.addItem(appMenu)
    }
    let menu = NSMenu()
    for peer in peers {
      let entry = menu.addItem(withTitle: "复制 " + peer.prefix(10).uppercased() + " 的剪贴板",
                               action: #selector(choose(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = peer
    }
    menu.addItem(.separator())
    let last = menu.addItem(withTitle: hotKey == nil ? "复制上次设备" : "复制上次设备    ⌥⇧V",
                            action: #selector(choose(_:)), keyEquivalent: "")
    last.target = self
    item?.menu = menu
    if let copy = menu.copy() as? NSMenu {
      copy.title = "剪贴板"
      copy.items.last?.title = "复制上次设备"
      copy.items.last?.keyEquivalent = "v"
      copy.items.last?.keyEquivalentModifierMask = [.option, .shift]
      appMenu.submenu = copy
    }
  }

  private func registerShortcut() {
    var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let key = EventHotKeyID(signature: 0x41424331, id: 1)
    let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, ref in
      guard let ref, let event else { return OSStatus(eventNotHandledErr) }
      var key = EventHotKeyID()
      guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
            key.signature == 0x41424331, key.id == 1 else { return OSStatus(eventNotHandledErr) }
      let bridge = Unmanaged<ClipboardBridge>.fromOpaque(ref).takeUnretainedValue()
      bridge.pullLast()
      return noErr
    }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    if status == noErr {
      RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(optionKey | shiftKey), key,
                          GetApplicationEventTarget(), 0, &hotKey)
    }
  }

  deinit {
    updateMenu([])
    DistributedNotificationCenter.default().removeObserver(self)
  }
}
