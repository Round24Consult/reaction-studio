// Draws captions and text overlays into images with Core Text. No UIKit, so it also builds
// for the macOS test harness.

import CoreGraphics
import CoreImage
import CoreText
import Foundation

enum TextRenderer {
  enum Kind: Hashable {
    /// Coloured text with a soft shadow.
    case plain
    /// Text on a rounded box.
    case box
    /// Coloured text with a thick dark outline.
    case outline
  }

  struct Spec: Hashable {
    var text: String
    /// Pixels; rounded so small gesture changes reuse images.
    var fontSize: Int
    var maxWidth: Int
    var kind: Kind
    /// 0xRRGGBBAA.
    var color: UInt32
    var boxColor: UInt32
    /// Character range drawn in `highlightColor` (the word being spoken).
    var highlight: Range<Int>?
    var highlightColor: UInt32
  }

  private static let lock = NSLock()
  private static var cache: [Spec: CIImage] = [:]

  /// The text as an image, origin at zero. Cached.
  static func image(_ spec: Spec) -> CIImage {
    lock.lock()
    if let hit = cache[spec] {
      lock.unlock()
      return hit
    }
    lock.unlock()
    let image = draw(spec)
    lock.lock()
    if cache.count > 300 { cache.removeAll() }
    cache[spec] = image
    lock.unlock()
    return image
  }

  static func cgColor(_ rgba: UInt32) -> CGColor {
    CGColor(
      srgbRed: CGFloat((rgba >> 24) & 0xFF) / 255, green: CGFloat((rgba >> 16) & 0xFF) / 255,
      blue: CGFloat((rgba >> 8) & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255)
  }

  private static func attributed(_ spec: Spec, font: CTFont, stroke: Bool) -> NSAttributedString {
    var alignment = CTTextAlignment.center
    let paragraph = withUnsafePointer(to: &alignment) { pointer in
      var setting = CTParagraphStyleSetting(
        spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)
      return CTParagraphStyleCreate(&setting, 1)
    }
    var attributes: [NSAttributedString.Key: Any] = [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor(spec.color),
      NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
    ]
    if stroke {
      // Positive width: outline only, as a percentage of the font size.
      attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = 22.0
      attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = cgColor(0x000000E6)
    }
    let string = NSMutableAttributedString(string: spec.text, attributes: attributes)
    if !stroke, let range = spec.highlight, range.upperBound <= (spec.text as NSString).length {
      string.addAttribute(
        NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: cgColor(spec.highlightColor),
        range: NSRange(location: range.lowerBound, length: range.count))
    }
    return string
  }

  private static func draw(_ spec: Spec) -> CIImage {
    let fontSize = CGFloat(max(4, spec.fontSize))
    let font =
      CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
      ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
    let fill = attributed(spec, font: font, stroke: false)
    let framesetter = CTFramesetterCreateWithAttributedString(fill)
    let fitted = CTFramesetterSuggestFrameSizeWithConstraints(
      framesetter, CFRange(location: 0, length: 0), nil,
      CGSize(width: CGFloat(max(8, spec.maxWidth)), height: .greatestFiniteMagnitude), nil)
    let textSize = CGSize(width: ceil(fitted.width) + 2, height: ceil(fitted.height) + 2)
    let padX: CGFloat
    let padY: CGFloat
    switch spec.kind {
    case .box:
      padX = fontSize * 0.45
      padY = fontSize * 0.25
    case .outline:
      padX = fontSize * 0.2
      padY = fontSize * 0.2
    case .plain:
      padX = fontSize * 0.25
      padY = fontSize * 0.25
    }
    let width = Int(textSize.width + 2 * padX)
    let height = Int(textSize.height + 2 * padY)
    guard width > 0, height > 0,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return CIImage.empty() }

    if spec.kind == .box {
      let box = CGRect(x: 0, y: 0, width: width, height: height)
      context.addPath(CGPath(roundedRect: box, cornerWidth: fontSize * 0.3, cornerHeight: fontSize * 0.3, transform: nil))
      context.setFillColor(cgColor(spec.boxColor))
      context.fillPath()
    }
    let textRect = CGRect(origin: CGPoint(x: padX, y: padY), size: textSize)
    func drawFrame(_ string: NSAttributedString) {
      let setter = CTFramesetterCreateWithAttributedString(string)
      let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: textRect, transform: nil), nil)
      CTFrameDraw(frame, context)
    }
    switch spec.kind {
    case .outline:
      drawFrame(attributed(spec, font: font, stroke: true))
      drawFrame(fill)
    case .plain:
      context.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.04), blur: fontSize * 0.18, color: cgColor(0x000000B3))
      drawFrame(fill)
    case .box:
      drawFrame(fill)
    }
    guard let cg = context.makeImage() else { return CIImage.empty() }
    return CIImage(cgImage: cg)
  }
}
