import PhotosUI
import QuickLook
import UserNotifications
import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var lanChannel: FlutterMethodChannel?
  private let documents = DocumentBridge()
  private var syncTask: UIBackgroundTaskIdentifier = .invalid
  private func endSyncTime() {
    if syncTask != .invalid {
      UIApplication.shared.endBackgroundTask(syncTask)
      syncTask = .invalid
    }
  }
  private var transferTask: UIBackgroundTaskIdentifier = .invalid

  private func endTransferTime() {
    guard transferTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(transferTask)
    transferTask = .invalid
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    let messenger = engineBridge.applicationRegistrar.messenger()
    let lan = FlutterMethodChannel(name: "abox/lan", binaryMessenger: messenger)
    lan.setMethodCallHandler(documents.handle)
    lanChannel = lan
    FolderBridge.watchNetwork(lan)
    FlutterMethodChannel(name: "abox/clipboard", binaryMessenger: messenger)
      .setMethodCallHandler(handleClipboard)
    let sync=FlutterMethodChannel(name:"abox/sync",binaryMessenger:messenger)
    sync.setMethodCallHandler { [weak self] call,result in
      guard let self else {result(false);return}
      if call.method=="conditions" {result(FolderBridge.conditions());return}
      if call.method=="observe",let roots=call.arguments as? [String] {
        FolderBridge.observe(roots,channel:sync)
      } else if call.method=="working" {
        if call.arguments as? Bool != true { self.endSyncTime() }
        else if self.syncTask == .invalid && UIApplication.shared.applicationState != .background {
          self.syncTask=UIApplication.shared.beginBackgroundTask(withName:"ABox folder sync") { [weak self] in
            sync.invokeMethod("expired",arguments:nil)
            self?.endSyncTime()
          }
        }
      }
      result(call.method != "working" || call.arguments as? Bool != true || self.syncTask != .invalid)
    }
    let share = FlutterMethodChannel(name: "abox/share", binaryMessenger: messenger)
    share.setMethodCallHandler { [weak self] call, result in
        if call.method == "progress", let self, let data = call.arguments as? [String: Any] {
          if data["active"] as? Bool != true { self.endTransferTime() }
          else if self.transferTask == .invalid && UIApplication.shared.applicationState != .background {
            self.transferTask = UIApplication.shared.beginBackgroundTask(withName: "ABox transfer") { [weak self] in
              share.invokeMethod("expired", arguments: nil)
              self?.endTransferTime()
            }
          }
          result(data["active"] as? Bool != true || self.transferTask != .invalid)
          return
        }
        guard call.method == "root" else { result(FlutterMethodNotImplemented); return }
        let group = "group." + Bundle.main.bundleIdentifier!
        result(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
          .appendingPathComponent("ShareQueue").path)
      }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }

  private var ready: Bool {
    UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
  }

  private func handleClipboard(_ call: FlutterMethodCall, result: FlutterResult) {
    let board = UIPasteboard.general
    switch call.method {
    case "state":
      result(["ready": ready, "locked": !UIApplication.shared.isProtectedDataAvailable,
              "version": board.changeCount, "mirrored": ready && board.contains(pasteboardTypes: ["com.apple.coredevice.dtpasteboardd.sync"])])
    case "read":
      guard ready else { result(["status": "locked"]); return }
      let version = board.changeCount
      guard let text = board.string, !text.isEmpty else { result(["status": "empty"]); return }
      guard ready && board.changeCount == version else { result(["status": "failed"]); return }
      guard text.utf8.count <= 65536 else { result(["status": "large"]); return }
      result(["status": "text", "text": text])
    case "write":
      guard ready, let args = call.arguments as? [String: Any],
            args["version"] as? Int == board.changeCount,
            let text = args["text"] as? String, !text.isEmpty, text.utf8.count <= 65536
      else { result(false); return }
      board.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
      result(ready && board.string?.utf8.elementsEqual(text.utf8) == true)
    default: result(FlutterMethodNotImplemented)
    }
  }
}

private final class DocumentBridge: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, QLPreviewControllerDelegate, QLPreviewControllerDataSource {
  private var preview: URL?
  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { preview == nil ? 0 : 1 }
  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    preview! as NSURL
  }
  func previewControllerDidDismiss(_ controller: QLPreviewController) {
    preview = nil
    finish(true)
  }
  private let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  private var root: URL { base.appendingPathComponent("abox/lan") }
  private var batch = false
  private var selectingSync = false
  private var selectingFolder = false
  private var pending: FlutterResult?
  private var exportDirectory: URL?

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "directory" { result(base.path); return }
    if FolderBridge.handle(call, result, root) { return }
    guard pending == nil else { result(nil); return }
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
      selectingSync = call.method=="syncPick"
      pending = result
      selectingFolder = true
      present(UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false))
    case "camera":
      guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
        result(FlutterError(code: "camera", message: "无可用相机", details: nil)); return
      }
      pending = result
      let picker = UIImagePickerController()
      picker.sourceType = .camera
      picker.delegate = self
      showPicker(picker)
    case "pasteFiles":
      let paste = UIPasteboard.general
      if let image = paste.image {
        pending = result
        stageImage(image)
      } else if let urls = paste.urls, !urls.isEmpty, urls.count <= 100, urls.allSatisfy({ $0.isFileURL }) {
        pending = result
        let dir = root.appendingPathComponent("outbox")
        copy { try FolderBridge.stage(urls, in: dir) } then: { self.finish($0) }
      } else { result(nil) }
    case "pickPhotos":
      pending = result
      var config = PHPickerConfiguration()
      config.filter = .images
      config.selectionLimit = 100
      config.preferredAssetRepresentationMode = .current
      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      showPicker(picker)
    case "pick", "pickFiles", "pickFolder":
      pending = result
      batch = call.method != "pick"
      let picker = UIDocumentPickerViewController(forOpeningContentTypes:
        call.method == "pickFolder" ? [.folder] : [.data], asCopy: false)
      picker.allowsMultipleSelection = batch
      present(picker)
    case "openApp":
      guard call.arguments as? String == "地图", let url = URL(string: "maps://") else { result(false); return }
      UIApplication.shared.open(url, options: [:]) { result($0) }
    case "openLink":
      guard let value = call.arguments as? String, let url = URL(string: value),
            let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
            url.host != nil, url.user == nil else { result(false); return }
      UIApplication.shared.open(url, options: [:]) { result($0) }
    case "openDocument":
      guard let args = call.arguments as? [String:String], let id = args["id"],
            id.utf8.count == 64, id.allSatisfy({ $0.isHexDigit }),
            let ext = args["ext"], ["png","jpg","jpeg","pdf","docx","xlsx","pptx","mp3","mp4","mov","m4a"].contains(ext)
            else { result(false); return }
      pending = result
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      exportDirectory = temp
      let target = temp.appendingPathComponent("ABox." + ext)
      let source = root.appendingPathComponent("inbox/" + id + ".data")
      copy {
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        return target
      } then: { url in
        guard QLPreviewController.canPreview(url as NSURL),
              let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let view = scene.keyWindow?.rootViewController, view.presentedViewController == nil else {
          self.finish(false); return
        }
        self.preview = url
        let controller = QLPreviewController()
        controller.dataSource = self
        controller.delegate = self
        view.present(controller, animated: true)
      }
    case "export", "exportTree":
      guard let args = call.arguments as? [String: String], let id = args["id"],
            id.utf8.count == 64, id.allSatisfy({ $0.isHexDigit }),
            let name = args["name"], !name.isEmpty, name != ".", name != "..",
            !name.contains("/"), !name.contains("\\") else { result(nil); return }
      pending = result
      let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      exportDirectory = temp
      let source = root.appendingPathComponent("inbox/\(id)." + (call.method == "exportTree" ? "tree" : "data"))
      let target = temp.appendingPathComponent(name)
      copy {
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        return target
      } then: { url in
        self.present(UIDocumentPickerViewController(forExporting: [url], asCopy: true))
      }
    default: result(FlutterMethodNotImplemented)
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true) {
      guard !results.isEmpty else { self.finish(nil); return }
      self.stagePhotos(results[...], rows: [])
    }
  }

  private func stagePhotos(_ photos: ArraySlice<PHPickerResult>, rows: [[String: Any]]) {
    guard let photo = photos.first else { finish(rows); return }
    let outbox = root.appendingPathComponent("outbox")
    // The URL supplied by Photos expires when loadFileRepresentation returns.
    photo.itemProvider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
      do {
        guard let url = url else { throw error ?? CocoaError(.fileReadUnknown) }
        let staged = try FolderBridge.stage([url], in: outbox)
        DispatchQueue.main.async {
          self.stagePhotos(photos.dropFirst(), rows: rows + staged)
        }
      } catch {
        for row in rows {
          if let token = row["token"] as? String {
            try? FileManager.default.removeItem(at: outbox.appendingPathComponent(token))
          }
        }
        DispatchQueue.main.async {
          self.finish(FlutterError(code: "photo", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private func present(_ picker: UIDocumentPickerViewController) {
    picker.delegate = self
    showPicker(picker)
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true) { self.finish(nil) }
  }
  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey:Any]) {
    picker.dismiss(animated: true) {
      guard let image = info[.originalImage] as? UIImage else { self.finish(nil); return }
      self.stageImage(image)
    }
  }
  private func stageImage(_ image: UIImage) {
    let dir = root.appendingPathComponent("outbox")
    copy {
      guard let data = image.pngData() else { throw CocoaError(.fileWriteUnknown) }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("图片-" + UUID().uuidString.prefix(8) + ".png")
      defer { try? FileManager.default.removeItem(at: url) }
      try data.write(to: url, options: .atomic)
      return try FolderBridge.stage([url], in: dir)
    } then: { self.finish($0) }
  }

  private func showPicker(_ picker: UIViewController) {
    guard let scene = UIApplication.shared.connectedScenes.first(where: {
      $0.activationState == .foregroundActive
    }) as? UIWindowScene, let view = scene.keyWindow?.rootViewController,
      view.presentedViewController == nil else { finish(nil); return }
    view.present(picker, animated: true)
  }

  private func finish(_ value: Any?) {
    if let temp = exportDirectory {
      try? FileManager.default.removeItem(at: temp)
      exportDirectory = nil
    }
    let callback = pending
    batch = false
    selectingFolder = false
    selectingSync = false
    pending = nil
    callback?(value)
  }

  private func copy<T>(_ work: @escaping () throws -> T, then: @escaping (T) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let value = try work()
        DispatchQueue.main.async { then(value) }
      } catch {
        DispatchQueue.main.async {
          self.finish(FlutterError(code: "file", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else { finish(nil); return }
    if selectingFolder { finish(selectingSync ? FolderBridge.syncGrant(url) : FolderBridge.grant(url)); return }
    if exportDirectory != nil { finish(true); return }
    let dir = root.appendingPathComponent("outbox")
    let multiple = batch
    copy { () -> Any in
      let rows = try FolderBridge.stage(urls, in: dir)
      if multiple { return rows }
      return rows[0]
    } then: { self.finish($0) }
  }
}
