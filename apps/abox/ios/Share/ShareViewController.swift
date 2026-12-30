import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
  private let status = UILabel()
  private let save = UIButton(type: .system)
  private let cancel = UIButton(type: .system)
  private var providers: [NSItemProvider] = []

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
    status.numberOfLines = 0
    status.textAlignment = .center
    status.text = "分享到 ABox · \(providers.count) 项\n保存后打开 ABox 选择接收设备。"
    save.setTitle("保存到 ABox", for: .normal)
    save.addTarget(self, action: #selector(collect), for: .touchUpInside)
    cancel.setTitle("取消", for: .normal)
    cancel.addTarget(self, action: #selector(close), for: .touchUpInside)
    let stack = UIStackView(arrangedSubviews: [status, save, cancel])
    stack.axis = .vertical
    stack.spacing = 18
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
    ])
  }

  @objc private func close() {
    extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
  }

  @objc private func collect() {
    save.isEnabled = false
    cancel.isEnabled = false
    status.text = "正在准备…"
    Task {
      do {
        let fm = FileManager.default
        let group = "group." + Bundle.main.bundleIdentifier!.dropLast(".Share".count)
        guard let base = fm.containerURL(forSecurityApplicationGroupIdentifier: group),
              (1...20).contains(providers.count) else { throw CocoaError(.fileWriteNoPermission) }
        let folder = base.appendingPathComponent("ShareQueue/\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
          var rows: [[String:String]] = []
          for provider in providers {
            rows.append(try await self.load(provider, into: folder))
          }
          try JSONSerialization.data(withJSONObject: rows).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
        } catch {
          try? fm.removeItem(at: folder)
          throw error
        }
        extensionContext?.completeRequest(returningItems: nil)
      } catch {
        status.text = "无法保存，请检查文件权限和空间。每次最多 20 项，单条文本最多 64 KiB。"
        cancel.isEnabled = true
        save.isEnabled = true
      }
    }
  }

  private func load(_ provider: NSItemProvider, into folder: URL) async throws -> [String:String] {
    let hasFile = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    if !hasFile && provider.canLoadObject(ofClass: NSURL.self) {
      let url: URL = try await withCheckedThrowingContinuation { done in
        provider.loadObject(ofClass: NSURL.self) { object, error in
          if let url = object as? URL { done.resume(returning: url) }
          else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
        }
      }
      if !url.isFileURL { return try text(url.absoluteString) }
    }
    if !hasFile && provider.suggestedName == nil && provider.canLoadObject(ofClass: NSString.self) &&
        !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      let value: String = try await withCheckedThrowingContinuation { done in
        provider.loadObject(ofClass: NSString.self) { object, error in
          if let value = object as? String { done.resume(returning: value) }
          else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
        }
      }
      return try text(value)
    }
    guard let type = provider.registeredTypeIdentifiers.first(where: {
      $0 != UTType.fileURL.identifier && UTType($0)?.conforms(to: .data) == true
    }) else { throw CocoaError(.fileReadUnsupportedScheme) }
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return try await withCheckedThrowingContinuation { done in
      provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
        do {
          guard let url, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw error ?? CocoaError(.fileReadUnknown)
          }
          var name = provider.suggestedName ?? url.lastPathComponent
          if (name as NSString).pathExtension.isEmpty, let ext = UTType(type)?.preferredFilenameExtension { name += "." + ext }
          try FileManager.default.copyItem(at: url, to: folder.appendingPathComponent(token))
          done.resume(returning: ["name":name,"token":token])
        } catch { done.resume(throwing: error) }
      }
    }
  }

  private func text(_ value: String) throws -> [String:String] {
    guard value.utf8.count <= 65536 else { throw CocoaError(.fileReadTooLarge) }
    return ["text": value]
  }
}
