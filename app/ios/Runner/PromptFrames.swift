import AVFoundation
import CoreText
import UIKit

/// A silent, seekable video source for the system Picture in Picture window.
/// Shape the script once. Even a long script only paints one viewport per tick.
final class PromptFrames {
  private static let width = 320.0
  private static let height = 160.0
  private static let scale = 3.0
  private static let inset = 20.0
  private static let background = UIColor(white: 0.055, alpha: 1).cgColor
  private static let accent = UIColor(red: 1, green: 0.73, blue: 0.67, alpha: 1)

  private let pool: CVPixelBufferPool
  private let lines: [(text: CTLine, x: Double)]
  private let digits: [CTLine]
  private let speed: Double
  private let lineHeight: Double
  private let baseline: Double
  private let top: Double
  private let travel: Double
  private let fade: CGGradient
  let duration: Double

  init?(settings: [String: Any]) {
    guard let raw = settings["script"] as? String else { return nil }
    let script = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !script.isEmpty else { return nil }
    func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
      guard let value = (settings[key] as? NSNumber)?.doubleValue, value.isFinite else { return fallback }
      return min(max(value, range.lowerBound), range.upperBound)
    }
    let size = number("size", 22, 16...40)
    let position = number("startPosition", 0.65, 0...1)
    let countdown = Int(number("countdown", 0, 0...10))
    speed = number("pointsPerSecond", 33.2, 8...80)
    let font: UIFont
    if let family = settings["fontFamily"] as? String {
      // The editor stores family names, which can differ from PostScript names.
      let descriptor = UIFontDescriptor(fontAttributes: [.family: family])
      font = UIFont(descriptor: descriptor.withSymbolicTraits(.traitBold) ?? descriptor, size: size)
    } else {
      font = UIFont.systemFont(ofSize: size, weight: .semibold)
    }
    let flush: Double
    switch settings["alignment"] as? String {
    case "center": flush = 0.5
    case "right": flush = 1
    default: flush = 0
    }
    let text = NSAttributedString(string: script, attributes: [.font: font, .foregroundColor: UIColor.white])
    let typesetter = CTTypesetterCreateWithAttributedString(text)
    let width = Self.width - 2 * Self.inset
    var rows: [(CTLine, Double)] = []
    var start = 0
    while start < text.length {
      let count = CTTypesetterSuggestLineBreak(typesetter, start, width)
      guard count > 0 else { return nil }
      let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
      rows.append((line, Self.inset + CTLineGetPenOffsetForFlush(line, flush, width)))
      start += count
    }
    lines = rows
    digits = (0..<countdown).map { index in
      CTLineCreateWithAttributedString(NSAttributedString(string: String(index + 1), attributes: [
        .font: UIFont.monospacedDigitSystemFont(ofSize: 14, weight: .bold), .foregroundColor: Self.accent
      ]))
    }

    // Match the in-app reader. The first and last lines both rest at the cue.
    lineHeight = size * 1.35
    baseline = (lineHeight + font.ascender + font.descender) / 2
    let available = Self.height - lineHeight
    let margin = min(lineHeight, available) * 0.25
    top = margin + (available - 2 * margin) * position
    travel = lineHeight * Double(rows.count - 1)
    duration = Double(countdown) + travel / speed + 1.5
    guard let clear = Self.background.copy(alpha: 0),
          let gradient = CGGradient(colorsSpace: nil,
      colors: [Self.background, clear, clear, Self.background] as CFArray,
      locations: [0, min(top, lineHeight * 0.65) / Self.height,
                  1 - min(available - top, lineHeight * 0.65) / Self.height, 1]) else { return nil }
    fade = gradient

    var pool: CVPixelBufferPool?
    let attributes: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: Int(Self.width * Self.scale),
      kCVPixelBufferHeightKey as String: Int(Self.height * Self.scale),
      kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
    ]
    guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess,
          let pool else { return nil }
    self.pool = pool
  }

  func sample(at time: CMTime) -> CMSampleBuffer? {
    var buffer: CVPixelBuffer?
    guard time.seconds.isFinite,
          CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
          let buffer, draw(buffer, at: max(0, time.seconds)),
          let format = try? CMVideoFormatDescription(imageBuffer: buffer) else { return nil }
    let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                                    presentationTimeStamp: time, decodeTimeStamp: .invalid)
    return try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
  }

  private func draw(_ buffer: CVPixelBuffer, at seconds: Double) -> Bool {
    guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return false }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let base = CVPixelBufferGetBaseAddress(buffer),
          let context = CGContext(data: base, width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags) else { return false }
    context.scaleBy(x: Self.scale, y: Self.scale)
    context.setFillColor(Self.background)
    context.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))

    // Core Text draws up from the bottom of the bitmap.
    let offset = min(travel, max(0, seconds - Double(digits.count)) * speed)
    let first = max(0, Int((offset - top) / lineHeight) - 1)
    let end = min(lines.count, Int((Self.height + offset - top) / lineHeight) + 2)
    for index in first..<end {
      let y = Self.height - top - baseline - Double(index) * lineHeight + offset
      context.textPosition = CGPoint(x: lines[index].x, y: y)
      CTLineDraw(lines[index].text, context)
    }
    context.drawLinearGradient(fade, start: CGPoint(x: 0, y: Self.height), end: .zero, options: [])

    // The countdown replaces the cue within the gutter so it never covers a word.
    let center = Self.height - top - lineHeight / 2
    if seconds > 0 && seconds < Double(digits.count) {
      let digit = digits[digits.count - Int(seconds) - 1]
      context.textPosition = CGPoint(x: CTLineGetPenOffsetForFlush(digit, 0.5, Self.inset), y: center - 5)
      CTLineDraw(digit, context)
    } else {
      context.setFillColor(Self.accent.cgColor)
      context.move(to: CGPoint(x: 8, y: center - 4))
      context.addLine(to: CGPoint(x: 14, y: center))
      context.addLine(to: CGPoint(x: 8, y: center + 4))
      context.fillPath()
    }
    return true
  }
}
