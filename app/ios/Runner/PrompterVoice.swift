import AVFoundation
import Flutter
import Speech
import UIKit

/// The camera owns the recording session. The prompter only taps its active mic
/// route and can stop independently without changing the session or saving audio.
final class PrompterVoice {
  static let shared = PrompterVoice()
  private var channel: FlutterMethodChannel?
  private var engine: AVAudioEngine?
  private var task: SFSpeechRecognitionTask?
  private var observers: [NSObjectProtocol] = []

  func register(with messenger: FlutterBinaryMessenger) {
    stop()
    channel = FlutterMethodChannel(name: "reaction_studio/prompter_voice", binaryMessenger: messenger)
    channel?.setMethodCallHandler { [self] call, result in
      switch call.method {
      case "authorize":
        SFSpeechRecognizer.requestAuthorization { _ in
          DispatchQueue.main.async { self.check(result, listen: false) }
        }
      case "start":
        stop()
        check(result, listen: true)
      case "stop":
        stop()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func check(_ result: FlutterResult, listen: Bool) {
    func fail(_ message: String) {
      result(FlutterError(code: "unavailable", message: message, details: nil))
    }
    guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
      return fail("Allow Speech Recognition for Reaction Studio in Settings to follow your voice.")
    }
    guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition,
          recognizer.isAvailable else {
      return fail("On-device speech recognition is unavailable for this iPhone’s language.")
    }
    guard listen else { return result(true) }
    let session = AVAudioSession.sharedInstance()
    guard UIApplication.shared.applicationState == .active,
          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
          session.isInputAvailable, session.inputNumberOfChannels > 0, session.sampleRate > 0 else {
      return fail("The microphone is unavailable for voice following.")
    }
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      return fail("The microphone has no active input.")
    }

    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    do {
      try installTap(input, request: request)
      self.engine = engine
      try engine.start()
    } catch {
      stop()
      return fail("Voice following could not start on this microphone.")
    }
    task = recognizer.recognitionTask(with: request) { [weak engine] recognition, error in
      DispatchQueue.main.async {
        // A cancelled task can still return results after the next take starts.
        guard let engine, self.engine === engine else { return }
        if let recognition {
          self.channel?.invokeMethod("transcript", arguments: recognition.bestTranscription.formattedString)
        }
        if error != nil || recognition?.isFinal == true {
          self.unavailable("On-device speech recognition ended.")
        }
      }
    }
    for name in [UIApplication.willResignActiveNotification, AVAudioSession.interruptionNotification,
                 Notification.Name.AVAudioEngineConfigurationChange] {
      let object = name == .AVAudioEngineConfigurationChange ? engine : nil
      let observer = NotificationCenter.default.addObserver(
        forName: name, object: object, queue: nil
      ) { [weak engine] _ in
        // Do not tear down the engine from its configuration callback.
        DispatchQueue.main.async {
          guard let engine, self.engine === engine else { return }
          self.unavailable("Voice following was interrupted.")
        }
      }
      observers.append(observer)
    }
    result(true)
  }

  private func installTap(_ input: AVAudioInputNode, request: SFSpeechAudioBufferRecognitionRequest) throws {
    #if compiler(>=6.4)
    if #available(iOS 27.0, *) {
      try input.installAudioTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
        request.append(AVAudioPCMBuffer(copying: buffer))
      }
      return
    }
    #endif
    input.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in request.append(buffer) }
  }

  private func unavailable(_ message: String) {
    stop()
    channel?.invokeMethod("unavailable", arguments: message)
  }

  private func stop() {
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    engine = nil
    task?.cancel()
    task = nil
  }
}
