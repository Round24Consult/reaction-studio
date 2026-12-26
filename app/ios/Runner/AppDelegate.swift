import AuthenticationServices
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    #if compiler(>=6.4) && canImport(ScreenCaptureKit)
    if #available(iOS 27.0, *), let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PhoneRecorder") {
      PhoneRecorder.shared.register(with: registrar.messenger())
    }
    #endif
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DeviceEngine") {
      DeviceEngine.shared.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "PrompterVoice") {
      PrompterVoice.shared.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "FloatingPrompter") {
      FloatingPrompter.register(with: registrar.messenger())
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WebAuth") {
      WebAuth.shared.register(with: registrar.messenger())
    }
  }
}

/// Opens a platform's login page in the system's secure login sheet (it shares Safari's cookies,
/// so you may already be signed in) and returns the URL the platform redirects to.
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
    session.prefersEphemeralWebBrowserSession = false
    self.session = session
    if !session.start() {
      self.session = nil
      result(FlutterError(code: "failed", message: "The login sheet could not open.", details: nil))
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first ?? ASPresentationAnchor()
  }
}
