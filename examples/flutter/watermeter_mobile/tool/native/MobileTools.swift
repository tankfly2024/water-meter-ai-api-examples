import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var tools: FlutterMethodChannel?
  override func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WaterMeterTools") else { return }
    let channel = FlutterMethodChannel(name: "com.watermeterai.mobile/tools", binaryMessenger: registrar.messenger())
    tools = channel
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "convertHeic":
        guard let data = call.arguments as? FlutterStandardTypedData, data.data.count <= 20 * 1024 * 1024 else {
          result(FlutterError(code: "image_size", message: "Image too large", details: nil)); return
        }
        DispatchQueue.global(qos: .userInitiated).async {
          guard let image = UIImage(data: data.data), image.size.width * image.size.height <= 50_000_000,
                let jpeg = image.jpegData(compressionQuality: 0.98) else {
            DispatchQueue.main.async { result(FlutterError(code: "heic_conversion", message: "Cannot convert image", details: nil)) }; return
          }
          DispatchQueue.main.async { result(FlutterStandardTypedData(bytes: jpeg)) }
        }
      case "exportCsv":
        guard let args = call.arguments as? [String: Any], let text = args["text"] as? String else { result(false); return }
        do {
          let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          let url = directory.appendingPathComponent("watermeter-readings.csv")
          try text.write(to: url, atomically: true, encoding: .utf8)
          guard let root = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows }).first(where: { $0.isKeyWindow })?.rootViewController else { result(false); return }
          var presenter = root
          while let presented = presenter.presentedViewController { presenter = presented }
          let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
          sheet.popoverPresentationController?.sourceView = presenter.view
          sheet.popoverPresentationController?.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
          presenter.present(sheet, animated: true)
          result(true)
        } catch { result(FlutterError(code: "export", message: "Cannot export CSV", details: nil)) }
      case "requestNotifications":
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, _ in
          DispatchQueue.main.async { result(allowed) }
        }
      case "notify":
        let args = call.arguments as? [String: String] ?? [:]
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            DispatchQueue.main.async { result(false) }; return
          }
          let content = UNMutableNotificationContent()
          content.title = args["title"] ?? "WaterMeter"; content.body = args["body"] ?? "Recognition completed"
          UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { _ in
            DispatchQueue.main.async { result(true) }
          }
        }
      default: result(FlutterMethodNotImplemented)
      }
      _ = self
    }
  }
}
