#if compiler(>=6.4) && canImport(ScreenCaptureKit)
import AVFoundation
import Flutter
import ScreenCaptureKit

/// Full-display recording is owned by the process, not the Flutter route.
/// Keep the last take until the library index and the project copy are saved.
@available(iOS 27.0, *)
final class PhoneRecorder: NSObject, SCContentSharingPickerObserver, SCRecordingOutputDelegate, SCStreamDelegate {
  static let shared = PhoneRecorder()
  private let picker = SCContentSharingPicker.shared
  private var stream: SCStream?
  private var output: SCRecordingOutput?
  private var audioActive = false
  private var state = "idle"
  private var message = ""
  private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("pending-phone-tutorial.mp4")

  func register(with messenger: FlutterBinaryMessenger) {
    if state == "idle", FileManager.default.fileExists(atPath: file.path) { state = "ready" }
    let channel = FlutterMethodChannel(name: "reaction_studio/phone_screen", binaryMessenger: messenger)
    channel.setMethodCallHandler { [self] call, result in
      do {
        switch call.method {
        case "status": break
        case "start":
          guard state == "idle", picker.isAvailable else {
            result(FlutterError(code: "busy", message: "Screen recording is unavailable.", details: nil))
            return
          }
          try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
          message = ""
          state = "choosing"
          var config = SCContentSharingPickerConfiguration()
          config.showsMicrophoneControl = true
          picker.defaultConfiguration = config
          picker.add(self)
          picker.isActive = true
          picker.present()
        case "stop":
          if let stream, state == "recording" || state == "starting" {
            finishing(stream)
            stream.stopCapture { error in
              guard let error else { return }
              DispatchQueue.main.async {
                if self.stream === stream { self.message = error.localizedDescription }
              }
            }
          }
        case "clear":
          if state == "ready" {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            state = "idle"
            message = ""
          }
        default: result(FlutterMethodNotImplemented); return
        }
        result(["state": state, "available": picker.isAvailable, "message": message,
                "path": state == "ready" ? file.path : ""] as [String: Any])
      } catch {
        result(FlutterError(code: "storage", message: error.localizedDescription, details: nil))
      }
    }
  }

  func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
    DispatchQueue.main.async { if self.state == "choosing" { self.end() } }
  }

  func contentSharingPickerStartDidFailWithError(_ error: Error) {
    DispatchQueue.main.async { if self.state == "choosing" { self.end(error.localizedDescription) } }
  }

  func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
    DispatchQueue.main.async {
      guard self.state == "choosing" else { return }
      self.state = "starting"
      do {
        if filter.isMicrophoneEnabled {
          let audio = AVAudioSession.sharedInstance()
          try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker])
          try audio.setActive(true)
          self.audioActive = true
        }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        let capture = SCStream(filter: filter, configuration: cfg, delegate: self)
        self.stream = capture
        let options = SCRecordingOutputConfiguration()
        options.outputURL = self.file
        options.outputFileType = .mp4
        options.mixesAudioWithMicrophone = true
        let recording = SCRecordingOutput(configuration: options, delegate: self)
        self.output = recording
        try capture.addRecordingOutput(recording)
        capture.startCapture { error in
          guard let error else { return }
          DispatchQueue.main.async {
            if self.stream === capture { self.end(error.localizedDescription) }
          }
        }
      } catch {
        self.end(error.localizedDescription)
      }
    }
  }

  func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
    DispatchQueue.main.async {
      if self.output === recordingOutput && self.state == "starting" { self.state = "recording" }
    }
  }

  func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
    DispatchQueue.main.async {
      if self.output === recordingOutput { self.end() }
    }
  }

  func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
    DispatchQueue.main.async {
      if self.output === recordingOutput { self.end(error.localizedDescription) }
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async {
      if self.stream === stream { self.finishing(stream) }
    }
  }

  // Stopping from the system indicator can precede finalization of the MP4.
  private func finishing(_ capture: SCStream) {
    guard state != "finishing" else { return }
    state = "finishing"
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
      if self.stream === capture { self.end("Recording was interrupted. Check the clip before sharing.") }
    }
  }

  private func end(_ error: String = "") {
    // Retry stop if the original stop failed or the writer timed out.
    if !error.isEmpty { stream?.stopCapture(completionHandler: nil) }
    stream = nil
    output = nil
    picker.remove(self)
    picker.isActive = false
    if audioActive {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      audioActive = false
    }
    state = FileManager.default.fileExists(atPath: file.path) ? "ready" : "idle"
    message = error
  }
}
#endif
