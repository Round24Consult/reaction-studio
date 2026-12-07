// Hardware H.264 encoding with VideoToolbox, tuned for live screen content: no frame reordering
// (lowest delay, decode order = display order), a keyframe at least every 2 seconds and on request.

import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

final class H264Encoder {
  /// Called for every encoded frame, with the parameter sets when the frame is a keyframe.
  var onFrame: ((MirrorWire.Format?, MirrorWire.Frame) -> Void)?

  private let bitrate: Int
  private let fps: Int
  private let lock = NSLock()
  private var session: VTCompressionSession?
  private var size = (width: 0, height: 0)
  private var keyframeRequested = true

  init(bitrate: Int, fps: Int) {
    self.bitrate = bitrate
    self.fps = fps
  }

  /// The next encoded frame will be a keyframe.
  func requestKeyframe() {
    lock.lock()
    keyframeRequested = true
    lock.unlock()
  }

  /// Encodes one picture captured at `timeMicros` (Mac clock). Call from one queue.
  func encode(_ pixelBuffer: CVPixelBuffer, timeMicros: UInt64) {
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    if session == nil || size.width != width || size.height != height {
      invalidate()
      guard makeSession(width: width, height: height) else { return }
    }
    guard let session else { return }
    lock.lock()
    let forceKeyframe = keyframeRequested
    keyframeRequested = false
    lock.unlock()
    let properties: CFDictionary? =
      forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
    let handler = onFrame
    let status = VTCompressionSessionEncodeFrame(
      session, imageBuffer: pixelBuffer,
      presentationTimeStamp: CMTime(value: CMTimeValue(timeMicros), timescale: 1_000_000),
      duration: .invalid, frameProperties: properties, infoFlagsOut: nil
    ) { status, _, sample in
      guard status == noErr, let sample, let output = H264Encoder.output(from: sample) else { return }
      handler?(output.format, output.frame)
    }
    if status != noErr {
      // Try again with a fresh session on the next picture.
      invalidate()
      requestKeyframe()
    }
  }

  func invalidate() {
    if let session {
      VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
      VTCompressionSessionInvalidate(session)
    }
    session = nil
  }

  private func makeSession(width: Int, height: Int) -> Bool {
    let specification: [CFString: Any] = [
      kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
    ]
    var newSession: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault, width: Int32(width), height: Int32(height),
      codecType: kCMVideoCodecType_H264, encoderSpecification: specification as CFDictionary,
      imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
      compressionSessionOut: &newSession)
    guard status == noErr, let newSession else { return false }
    let settings: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_AverageBitRate: bitrate,
      kVTCompressionPropertyKey_ExpectedFrameRate: fps,
      kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2,
    ]
    for (key, value) in settings {
      VTSessionSetProperty(newSession, key: key, value: value as CFTypeRef)
    }
    VTCompressionSessionPrepareToEncodeFrames(newSession)
    session = newSession
    size = (width, height)
    requestKeyframe()
    return true
  }

  /// The wire frame (and parameter sets, for keyframes) in an encoded sample.
  static func output(from sample: CMSampleBuffer) -> (format: MirrorWire.Format?, frame: MirrorWire.Frame)? {
    guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
    let length = CMBlockBufferGetDataLength(block)
    var avcc = Data(count: length)
    let copied = avcc.withUnsafeMutableBytes {
      CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
    }
    guard copied == noErr else { return nil }
    var keyframe = true
    if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
      CFArrayGetCount(attachments) > 0
    {
      let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFDictionary.self)
      if let notSync = CFDictionaryGetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque()) {
        keyframe = !CFBooleanGetValue(unsafeBitCast(notSync, to: CFBoolean.self))
      }
    }
    var format: MirrorWire.Format?
    if keyframe, let description = CMSampleBufferGetFormatDescription(sample) {
      format = parameterSets(description)
    }
    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
    let micros = UInt64(max(0, CMTimeConvertScale(pts, timescale: 1_000_000, method: .default).value))
    return (format, MirrorWire.Frame(timeMicros: micros, keyframe: keyframe, avcc: avcc))
  }

  static func parameterSets(_ description: CMFormatDescription) -> MirrorWire.Format? {
    func set(_ index: Int) -> Data? {
      var pointer: UnsafePointer<UInt8>?
      var size = 0
      let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        description, parameterSetIndex: index, parameterSetPointerOut: &pointer,
        parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
      guard status == noErr, let pointer else { return nil }
      return Data(bytes: pointer, count: size)
    }
    guard let sps = set(0), let pps = set(1) else { return nil }
    return MirrorWire.Format(sps: sps, pps: pps)
  }
}
