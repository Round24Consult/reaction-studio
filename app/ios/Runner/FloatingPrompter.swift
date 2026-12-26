import AVFoundation
import AVKit
import Flutter
import UIKit

private final class PromptVideoView: UIView {
  override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
  var videoLayer: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
}

/// Owns a single silent script video. Flutter stops drawing when Camera is on
/// screen, so both the clock and the picture-in-picture controls live in iOS.
final class FloatingPrompter: NSObject, AVPictureInPictureControllerDelegate,
  AVPictureInPictureSampleBufferPlaybackDelegate {
  private(set) static var current: FloatingPrompter?

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "reaction_studio/floating_prompter", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "start":
        start(settings: call.arguments as? [String: Any], result: result) {
          channel.invokeMethod("stopped", arguments: nil)
        }
      case "stop":
        current?.controller?.stopPictureInPicture()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func start(settings: [String: Any]?, result: @escaping FlutterResult, onStop: @escaping () -> Void) {
    guard current == nil else {
      return result(error("Close the other floating script first."))
    }
    guard AVPictureInPictureController.isPictureInPictureSupported() else {
      return result(error("Picture in Picture isn’t available on this device."))
    }
    guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
      .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
      let settings,
      let frames = PromptFrames(settings: settings),
      let session = FloatingPrompter(frames: frames, onStop: onStop, result: result)
    else {
      return result(error("Couldn’t prepare the floating script. Try again in Reaction Studio."))
    }
    current = session
    session.start(in: window)
  }

  private static func error(_ message: String) -> FlutterError {
    FlutterError(code: "floating_unavailable", message: message, details: nil)
  }

  private let onStop: () -> Void
  private var startResult: FlutterResult?
  private let frames: PromptFrames
  private let view = PromptVideoView()
  private var layer: AVSampleBufferDisplayLayer { view.videoLayer }
  private let clock: CMTimebase
  private(set) var controller: AVPictureInPictureController?
  private var readiness: NSKeyValueObservation?
  private var timer: Timer?
  private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
  private var renderer: AVQueuedSampleBufferRendering {
    if #available(iOS 17.0, *) { return layer.sampleBufferRenderer }
    return layer
  }

  private init?(frames: PromptFrames, onStop: @escaping () -> Void, result: @escaping FlutterResult) {
    self.frames = frames
    self.onStop = onStop
    self.startResult = result
    guard let clock = try? CMTimebase(sourceClock: CMClock.hostTimeClock) else { return nil }
    self.clock = clock
    super.init()
    layer.controlTimebase = clock
  }

  private func start(in window: UIWindow) {
    // Studio has closed its capture session. Leave the microphone entirely
    // to the recording app, and let that app mix with silent video playback.
    let session = AVAudioSession.sharedInstance()
    previousAudio = (session.category, session.mode, session.categoryOptions)
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try session.setCategory(.playback, mode: .moviePlayback, options: .mixWithOthers)
        try session.setActive(true)
        DispatchQueue.main.async { self.present(in: window) }
      } catch {
        DispatchQueue.main.async { self.finish("Couldn’t start playback. Close any active recording and try again.") }
      }
    }
  }

  private func present(in window: UIWindow) {
    let safe = window.safeAreaLayoutGuide.layoutFrame
    let width = min(safe.width - 40, 360)
    view.frame = CGRect(x: safe.midX - width / 2, y: safe.minY + 32, width: width, height: width / 2)
    layer.cornerRadius = 14
    layer.masksToBounds = true
    window.addSubview(view)
    guard let first = frames.sample(at: .zero) else {
      return finish("Couldn’t draw the floating script.")
    }
    renderer.enqueue(first)
    let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
    let pip = AVPictureInPictureController(contentSource: source)
    controller = pip
    pip.delegate = self
    readiness = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
      // Give Core Animation a chance to commit the source view and first
      // frame before asking the system to animate it into the PiP scene.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        guard let self, self.readiness != nil, let pip = self.controller, pip.isPictureInPicturePossible else { return }
        self.readiness = nil
        pip.startPictureInPicture()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
      guard let self, self.startResult != nil else { return }
      self.controller?.stopPictureInPicture()
      self.finish("Picture in Picture didn’t open. Close other floating videos and try again.")
    }
  }

  private func finish(_ message: String? = nil) {
    guard Self.current === self else { return }
    readiness = nil
    timer?.invalidate()
    controller?.delegate = nil
    controller = nil
    renderer.flush()
    view.removeFromSuperview()
    if let (category, mode, options) = previousAudio {
      previousAudio = nil
      DispatchQueue.global(qos: .userInitiated).async {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(category, mode: mode, options: options)
        DispatchQueue.main.async { self.complete(message) }
      }
    }
  }

  private func complete(_ message: String?) {
    Self.current = nil
    if let result = startResult {
      startResult = nil
      result(Self.error(message ?? "Picture in Picture closed before the script opened."))
    } else {
      onStop()
    }
  }

  func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
    // Wait for the reader to tap Play after switching to Camera.
    pictureInPictureController.invalidatePlaybackState()
    let result = startResult
    startResult = nil
    result?(true)
  }

  func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                  failedToStartPictureInPictureWithError error: Error) {
    NSLog("Picture in Picture failed: %@", error as NSError)
    finish("Couldn’t open Picture in Picture. \(error.localizedDescription)")
  }

  func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
    finish()
  }

  func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
    // The prompt page stays underneath PiP until didStop.
    completionHandler(true)
  }

  private func draw() {
    if #available(iOS 17.0, *) {
      if layer.sampleBufferRenderer.requiresFlushToResumeDecoding { renderer.flush() }
    } else if layer.requiresFlushToResumeDecoding { renderer.flush() }
    if renderer.isReadyForMoreMediaData, let sample = frames.sample(at: clock.time) {
      renderer.enqueue(sample)
    }
  }

  // AVKit treats a finite playable range as half-open. Keep the paused
  // clock on the final frame so the system Play button can replay the script.
  private var lastFrame: CMTime {
    CMTime(seconds: frames.duration, preferredTimescale: 600) - CMTime(value: 1, timescale: 30)
  }

  private func seek(_ seconds: Double) {
    renderer.flush()
    try? clock.setTime(min(lastFrame, CMTime(seconds: max(0, seconds), preferredTimescale: 600)))
    draw()
  }

  private func play(_ playing: Bool) {
    timer?.invalidate()
    timer = nil
    if playing {
      if clock.time >= lastFrame { seek(0) }
      let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
        guard let self else { return }
        if self.clock.time >= self.lastFrame {
          self.play(false)
        } else {
          self.draw()
        }
      }
      self.timer = timer
      RunLoop.main.add(timer, forMode: .common)
    }
    try? clock.setRate(playing ? 1 : 0)
    if !playing && clock.time >= lastFrame { seek(lastFrame.seconds) }
    controller?.invalidatePlaybackState()
  }

  func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
    play(playing)
  }

  func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
    timer == nil
  }

  func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
    CMTimeRange(start: .zero, duration: CMTime(seconds: frames.duration, preferredTimescale: 600))
  }

  func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                  skipByInterval interval: CMTime, completion: @escaping () -> Void) {
    let target = clock.time.seconds + interval.seconds
    if target >= lastFrame.seconds { play(false) }
    seek(target)
    pictureInPictureController.invalidatePlaybackState()
    completion()
  }

  func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                  didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
}
