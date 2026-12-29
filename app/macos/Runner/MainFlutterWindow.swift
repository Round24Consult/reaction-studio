import Cocoa
import FlutterMacOS
import AuthenticationServices
import reaction_composer

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  private var dropChannel: FlutterMethodChannel?
  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    DesktopActivity.busy ? [] : .copy
  }
  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard !DesktopActivity.busy else { return false }
    let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly:true]) as? [URL] ?? []
    guard !urls.isEmpty else { return false }
    dropChannel?.invokeMethod("import", arguments: urls.map(\.path))
    return true
  }
  override func performClose(_ sender: Any?) {
    if DesktopActivity.busy { DesktopActivity.warn(); return }
    super.performClose(sender)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(NSRect(x: windowFrame.minX, y: windowFrame.minY, width: 1280, height: 850), display: true)
    self.minSize = NSSize(width: 900, height: 650)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerForDraggedTypes([.fileURL])
    dropChannel = FlutterMethodChannel(name: "reaction_studio/desktop_files", binaryMessenger: flutterViewController.engine.binaryMessenger)
    WebAuth.shared.register(with: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

final class WebAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
  static let shared = WebAuth()
  private var session: ASWebAuthenticationSession?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "reaction_studio/web_auth", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "authenticate",
        let args = call.arguments as? [String: Any],
        let urlString = args["url"] as? String, let url = URL(string: urlString),
        let scheme = args["callbackScheme"] as? String
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.start(url: url, scheme: scheme, result: result)
    }
  }

  private func start(url: URL, scheme: String, result: @escaping FlutterResult) {
    session?.cancel()
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] callback, error in
      self?.session = nil
      if let callback {
        result(callback.absoluteString)
      } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
        result(FlutterError(code: "cancelled", message: "Login cancelled.", details: nil))
      } else {
        result(FlutterError(code: "failed", message: error?.localizedDescription ?? "Login failed.", details: nil))
      }
    }
    session.presentationContextProvider = self
    session.prefersEphemeralWebBrowserSession = true
    self.session = session
    if !session.start() {
      self.session = nil
      result(FlutterError(code: "failed", message: "The login sheet could not open.", details: nil))
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
  }
}
