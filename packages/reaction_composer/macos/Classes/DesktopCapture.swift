import AppKit
import AVFoundation
import ScreenCaptureKit
import FlutterMacOS
import CoreImage

public enum DesktopActivity {
  public static var recording = false
  public static var publishing = false
  public static var busy: Bool { recording || publishing }
  public static func warn() {
    let alert = NSAlert(); alert.messageText = "A recording or upload is active"
    alert.informativeText = "Stop and save your recording, or wait for publishing to finish, before closing Reaction Studio."
    alert.addButton(withTitle:"Keep open"); alert.runModal()
  }
}

private final class CaptureTexture: NSObject, FlutterTexture {
  let lock = NSLock()
  var frame: CVPixelBuffer?
  func set(_ pixel: CVPixelBuffer) { lock.lock(); frame = pixel; lock.unlock() }
  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock(); defer { lock.unlock() }
    return frame.map { Unmanaged.passRetained($0) }
  }
}

private final class CaptureFile {
  let writer: AVAssetWriter
  let video: AVAssetWriterInput
  let audio: AVAssetWriterInput
  let adaptor: AVAssetWriterInputPixelBufferAdaptor
  let size: CGSize
  let context = CIContext()
  var count = 0
  init(path: String, size: CGSize, epoch: CMTime) throws {
    self.size = size
    writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: .mov)
    video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
    audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:48000, AVNumberOfChannelsKey:2, AVEncoderBitRateKey:128000])
    video.expectsMediaDataInRealTime = true; audio.expectsMediaDataInRealTime = true
    adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String:Int(size.width), kCVPixelBufferHeightKey as String:Int(size.height), kCVPixelBufferIOSurfacePropertiesKey as String:[:]])
    guard writer.canAdd(video), writer.canAdd(audio) else { throw NSError(domain:"Capture",code:1,userInfo:[NSLocalizedDescriptionKey:"Cannot configure recording."]) }
    writer.add(video); writer.add(audio)
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime:epoch)
  }
  func append(_ pixel: CVPixelBuffer, at time: CMTime) {
    guard writer.status == .writing, video.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
    var buffer: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&buffer) == kCVReturnSuccess, let buffer else { return }
    let image = CIImage(cvPixelBuffer:pixel)
    let scale = min(size.width/image.extent.width,size.height/image.extent.height)
    let scaled = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
    let fitted = scaled.transformed(by:CGAffineTransform(translationX:(size.width-scaled.extent.width)/2, y:(size.height-scaled.extent.height)/2))
    context.render(fitted.composited(over:CIImage(color:.black).cropped(to:CGRect(origin:.zero,size:size))),to:buffer)
    if adaptor.append(buffer,withPresentationTime:time) { count += 1 }
  }
  func appendAudio(_ sample: CMSampleBuffer) {
    if writer.status == .writing && audio.isReadyForMoreMediaData { audio.append(sample) }
  }
  func finish(at end: CMTime) async throws {
    guard writer.status == .writing else { throw writer.error ?? NSError(domain:"Capture",code:2,userInfo:[NSLocalizedDescriptionKey:"Recording failed."]) }
    writer.endSession(atSourceTime:end); video.markAsFinished(); audio.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed, count > 0 else { throw writer.error ?? NSError(domain:"Capture",code:3,userInfo:[NSLocalizedDescriptionKey:"No video frames were recorded."]) }
  }
}

final class DesktopCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, SCStreamOutput, SCStreamDelegate {
  private let registry: FlutterTextureRegistry
  private let queue = DispatchQueue(label:"reaction.desktop.capture")
  private let session = AVCaptureSession()
  private var cameraInput: AVCaptureDeviceInput?
  private var stream: SCStream?
  private let cameraTexture = CaptureTexture(), screenTexture = CaptureTexture()
  private var cameraID: Int64 = 0, screenID: Int64 = 0
  private var cameraFile: CaptureFile?, screenFile: CaptureFile?
  private var frameTimer: DispatchSourceTimer?
  private var epoch: CMTime?
  private var cameraPath = "", screenPath = ""
  private var cameraEnabled = true
  private var failure: String?
  private var black: CVPixelBuffer?
  private var currentSource = ""
  private var channel: FlutterMethodChannel!
  static private var retained: DesktopCapture?

  init(registry: FlutterTextureRegistry) {
    self.registry = registry
    super.init()
    // Plugin registration can run before Flutter's engine is ready. Register
    // lazily on the first Dart call instead; macOS returns 0 on failure.
    CVPixelBufferCreate(nil,1280,720,kCVPixelFormatType_32BGRA,[kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&black)
    if let black { CIContext().render(CIImage(color:.black).cropped(to:CGRect(x:0,y:0,width:1280,height:720)),to:black) }
  }
  static func register(_ registrar: FlutterPluginRegistrar) {
    let instance = DesktopCapture(registry:registrar.textures)
    retained = instance
    let channel = FlutterMethodChannel(name:"reaction_studio/desktop_capture",binaryMessenger:registrar.messenger)
    instance.channel = channel
    channel.setMethodCallHandler { [weak instance] call,result in
      guard let instance else { return }
      Task { @MainActor in
        do { result(try await instance.handle(call)) }
        catch { result(FlutterError(code:"capture",message:error.localizedDescription,details:nil)) }
      }
    }
  }
  private func devices(_ type: AVMediaType) -> [AVCaptureDevice] {
    AVCaptureDevice.devices(for:type)
  }
  private func handle(_ call: FlutterMethodCall) async throws -> Any? {
    let args = call.arguments as? [String:Any] ?? [:]
    switch call.method {
    #if DEBUG
    case "testFrames":
      let path = args["path"] as! String
      let file = try CaptureFile(path:path,size:CGSize(width:320,height:240),epoch:.zero)
      let context = CIContext()
      for index in 0..<60 {
        let width = index < 30 ? 640 : 240
        let height = index < 30 ? 360 : 640
        var pixel: CVPixelBuffer?
        CVPixelBufferCreate(nil,width,height,kCVPixelFormatType_32BGRA,[kCVPixelBufferIOSurfacePropertiesKey:[:]] as CFDictionary,&pixel)
        guard let pixel else { throw problem("No test pixel buffer.") }
        context.render(CIImage(color:index < 30 ? .red : .blue).cropped(to:CGRect(x:0,y:0,width:width,height:height)),to:pixel)
        var attempts = 0
        while !file.video.isReadyForMoreMediaData && attempts < 1000 { try await Task.sleep(nanoseconds:1_000_000); attempts += 1 }
        file.append(pixel,at:CMTime(value:Int64(index),timescale:30))
      }
      try await file.finish(at:CMTime(seconds:2,preferredTimescale:600))
      return path
    #endif
    case "publishing": DesktopActivity.publishing = args["active"] as? Bool ?? false; return nil
    case "devices":
      try await ensurePreviewTextures()
      return ["cameras":devices(.video).map {["id":$0.uniqueID,"name":$0.localizedName]},"microphones":devices(.audio).map {["id":$0.uniqueID,"name":$0.localizedName]},"cameraTexture":cameraID,"screenTexture":screenID]
    case "sources":
      let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
      return content.displays.map {["id":"display:\($0.displayID)","name":"Display \($0.displayID) · \($0.width)×\($0.height)"]} + content.windows.filter {$0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier && $0.frame.width > 100 && $0.frame.height > 100}.map {["id":"window:\($0.windowID)","name":"\($0.owningApplication?.applicationName ?? "Window") — \($0.title ?? "Untitled")"]}
    case "prepare":
      try await ensurePreviewTextures()
      guard epoch == nil else { throw problem("Stop recording before changing the microphone.") }
      let wantsCamera = args["camera"] as? String ?? ""
      if !wantsCamera.isEmpty && !AVCaptureDevice.authorizationStatus(for:.video).isAuthorized {
        guard await AVCaptureDevice.requestAccess(for:.video) else { throw problem("Allow Camera access in System Settings → Privacy & Security.") }
      }
      guard await AVCaptureDevice.requestAccess(for:.audio) else { throw problem("Allow Microphone access in System Settings → Privacy & Security.") }
      try await onQueue {
        self.session.stopRunning(); self.session.beginConfiguration()
        self.session.inputs.forEach { self.session.removeInput($0) }; self.session.outputs.forEach { self.session.removeOutput($0) }
        self.cameraInput = nil
        do {
          if !wantsCamera.isEmpty { try self.addCamera(wantsCamera) }
          self.cameraEnabled = !wantsCamera.isEmpty
          let micID = args["microphone"] as? String
          guard let mic = self.devices(.audio).first(where:{$0.uniqueID == micID}) ?? AVCaptureDevice.default(for:.audio) else { throw self.problem("No microphone is available.") }
          let input = try AVCaptureDeviceInput(device:mic)
          guard self.session.canAddInput(input) else { throw self.problem("Microphone is unavailable.") }
          self.session.addInput(input)
          let audio = AVCaptureAudioDataOutput(); audio.setSampleBufferDelegate(self,queue:self.queue)
          guard self.session.canAddOutput(audio) else { throw self.problem("Cannot capture microphone audio.") }
          self.session.addOutput(audio)
          let video = AVCaptureVideoDataOutput(); video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA]
          video.setSampleBufferDelegate(self,queue:self.queue)
          if self.session.canAddOutput(video) { self.session.addOutput(video) }
          self.session.commitConfiguration(); self.session.startRunning()
        } catch { self.session.commitConfiguration(); throw error }
      }
      return nil
    case "source":
      let id = args["id"] as? String ?? ""
      if id.isEmpty { if let stream { try await stream.stopCapture() }; stream = nil; currentSource = ""; return nil }
      let content = try await SCShareableContent.excludingDesktopWindows(true,onScreenWindowsOnly:true)
      let filter: SCContentFilter
      if id.hasPrefix("display:"), let display = content.displays.first(where:{"display:\($0.displayID)" == id}) {
        filter = SCContentFilter(display:display,excludingApplications:content.applications.filter {$0.processID == ProcessInfo.processInfo.processIdentifier},exceptingWindows:[])
      } else if let window = content.windows.first(where:{"window:\($0.windowID)" == id}) {
        filter = SCContentFilter(desktopIndependentWindow:window)
      } else { throw problem("This source is no longer available. Refresh the list.") }
      if let stream { try await stream.updateContentFilter(filter) }
      else {
        let config = SCStreamConfiguration(); config.width = 1920; config.height = 1080
        config.scalesToFit = true; config.preservesAspectRatio = true
        config.minimumFrameInterval = CMTime(value:1,timescale:30); config.queueDepth = 5
        config.capturesAudio = true; config.excludesCurrentProcessAudio = true; config.sampleRate = 48000; config.channelCount = 2
        let next = SCStream(filter:filter,configuration:config,delegate:self)
        try next.addStreamOutput(self,type:.screen,sampleHandlerQueue:queue)
        try next.addStreamOutput(self,type:.audio,sampleHandlerQueue:queue)
        try await next.startCapture(); stream = next
      }
      currentSource = id; return nil
    case "camera":
      let id = args["id"] as? String ?? ""
      try await onQueue {
        let previous = self.cameraInput
        self.session.beginConfiguration(); defer { self.session.commitConfiguration() }
        if let previous { self.session.removeInput(previous) }
        do { try self.addCamera(id); self.cameraEnabled = true }
        catch { if let previous, self.session.canAddInput(previous) { self.session.addInput(previous); self.cameraInput = previous }; throw error }
      }
      return nil
    case "start":
      guard epoch == nil else { throw problem("A recording is already running.") }
      let directory = args["directory"] as? String ?? ""
      guard !directory.isEmpty, session.isRunning else { throw problem("Prepare the camera and microphone first.") }
      if currentSource.isEmpty && !cameraEnabled { throw problem("Choose a camera or a screen to record.") }
      try FileManager.default.createDirectory(atPath:directory,withIntermediateDirectories:true)
      cameraPath = directory + "/camera.mov"; screenPath = directory + "/screen.mov"
      try await onQueue {
        let start = CMClockGetTime(CMClockGetHostTimeClock())
        self.cameraFile = try CaptureFile(path:self.cameraPath,size:CGSize(width:1280,height:720),epoch:start)
        do {
          self.screenFile = self.currentSource.isEmpty ? nil : try CaptureFile(path:self.screenPath,size:CGSize(width:1920,height:1080),epoch:start)
          self.failure = nil; self.epoch = start; DesktopActivity.recording = true
          let timer = DispatchSource.makeTimerSource(queue:self.queue)
          timer.schedule(deadline:.now(),repeating:1.0/30)
          timer.setEventHandler { [weak self] in
            guard let self, self.epoch != nil else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            let camera = self.cameraEnabled && (self.cameraInput?.device.isConnected ?? false) ? self.cameraTexture.copyPixelBuffer()?.takeRetainedValue() : (self.cameraEnabled ? self.black : self.screenTexture.copyPixelBuffer()?.takeRetainedValue())
            if let camera { self.cameraFile?.append(camera,at:now) }
            if let screen = self.screenTexture.copyPixelBuffer()?.takeRetainedValue() { self.screenFile?.append(screen,at:now) }
            if !self.cameraEnabled || !(self.cameraInput?.device.isConnected ?? false), let black = self.black {
              self.cameraTexture.set(black); self.registry.textureFrameAvailable(self.cameraID)
            }
          }
          self.frameTimer = timer; timer.resume()
        } catch { self.cameraFile?.writer.cancelWriting(); self.cameraFile = nil; throw error }
      }
      return nil
    case "status":
      return ["recording":epoch != nil,"error":failure ?? "","cameraConnected":cameraInput?.device.isConnected ?? false]
    case "stop":
      let files: (CaptureFile?,CaptureFile?,CMTime,Double) = try await onQueue {
        guard let start = self.epoch else { throw self.problem("No recording is active.") }
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        let result = (self.cameraFile,self.screenFile,end,CMTimeSubtract(end,start).seconds)
        self.frameTimer?.cancel(); self.frameTimer = nil; self.epoch = nil; self.cameraFile = nil; self.screenFile = nil
        return result
      }
      defer { DesktopActivity.recording = false }
      var finishError: Error?
      do { try await files.0?.finish(at:files.2) } catch { finishError = error }
      do { try await files.1?.finish(at:files.2) } catch { if finishError == nil { finishError = error } }
      if let finishError { throw finishError }
      return ["camera":cameraPath,"screen":files.1 == nil ? "" : screenPath,"duration":files.3,"warning":failure ?? ""]
    case "dispose":
      guard epoch == nil else { throw problem("Stop and save the recording first.") }
      if let stream { try await stream.stopCapture() }; stream = nil; currentSource = ""
      try await onQueue { self.session.stopRunning() }; return nil
    default: return FlutterMethodNotImplemented
    }
  }
  @MainActor
  private func ensurePreviewTextures() throws {
    if cameraID == 0 { cameraID = registry.register(cameraTexture) }
    if screenID == 0 { screenID = registry.register(screenTexture) }
    guard cameraID != 0, screenID != 0 else {
      throw problem("The video preview could not start. Reopen Desktop studio and try again.")
    }
  }
  private func addCamera(_ id: String) throws {
    guard let device = devices(.video).first(where:{$0.uniqueID == id}) else { throw problem("Camera disconnected. Choose another angle.") }
    let input = try AVCaptureDeviceInput(device:device)
    guard session.canAddInput(input) else { throw problem("Camera is busy or unsupported.") }
    session.addInput(input); cameraInput = input
  }
  private func problem(_ text: String) -> NSError { NSError(domain:"ReactionCapture",code:1,userInfo:[NSLocalizedDescriptionKey:text]) }
  private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { cont in queue.async { do { cont.resume(returning:try work()) } catch { cont.resume(throwing:error) } } }
  }
  func captureOutput(_ output: AVCaptureOutput,didOutput sampleBuffer: CMSampleBuffer,from connection: AVCaptureConnection) {
    let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    if output is AVCaptureVideoDataOutput, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) {
      cameraTexture.set(pixel); registry.textureFrameAvailable(cameraID)

    } else if let epoch, time >= epoch { cameraFile?.appendAudio(sampleBuffer) }
  }
  func stream(_ stream: SCStream,didOutputSampleBuffer sampleBuffer: CMSampleBuffer,of type: SCStreamOutputType) {
    let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
    if type == .screen, let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) {
      screenTexture.set(pixel); registry.textureFrameAvailable(screenID)
    } else if type == .audio, let epoch, time >= epoch { screenFile?.appendAudio(sampleBuffer) }
  }
  func stream(_ stream: SCStream,didStopWithError error: Error) {
    queue.async { self.failure = "Screen capture stopped: \(error.localizedDescription). Stop to save the recording." }
  }
}
private extension AVAuthorizationStatus { var isAuthorized: Bool { self == .authorized } }
