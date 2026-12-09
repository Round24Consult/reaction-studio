// Smoother skin, and looking at one frame to suggest an enhancement or better light on a face.
// All Core Image and Vision, on the device.

import AVFoundation
import CoreImage
import Vision

enum Retouch {
  /// Maps a colour to white where it looks like skin, black elsewhere (soft edges), as a
  /// 32x32x32 cube for CIColorCube. Skin sits in a narrow band of the YCbCr chroma plane,
  /// whatever the skin tone.
  static let skinCube: Data = {
    let n = 32
    var data = [Float](repeating: 0, count: n * n * n * 4)
    for b in 0..<n {
      for g in 0..<n {
        for r in 0..<n {
          let rf = Float(r) / Float(n - 1), gf = Float(g) / Float(n - 1), bf = Float(b) / Float(n - 1)
          let y = 255 * (0.299 * rf + 0.587 * gf + 0.114 * bf)
          let cb = 128 - 37.797 * rf - 74.203 * gf + 112 * bf
          let cr = 128 + 112 * rf - 93.786 * gf - 18.214 * bf
          // Distance outside the skin box, in chroma units, faded over 12 units.
          let dcb = max(0, 77 - cb, cb - 127)
          let dcr = max(0, 133 - cr, cr - 173)
          var m = max(0, 1 - (dcb + dcr) / 12)
          if y < 35 { m *= max(0, (y - 20) / 15) }
          let i = (b * n * n + g * n + r) * 4
          data[i] = m
          data[i + 1] = m
          data[i + 2] = m
          data[i + 3] = 1
        }
      }
    }
    return data.withUnsafeBufferPointer { Data(buffer: $0) }
  }()

  /// Softens skin by `amount` (0...1), leaving eyes, hair and the background sharp. The skin
  /// mask is found at a quarter of the size and the softening done at half, which looks the same
  /// and keeps exports quick.
  static func smoothSkin(_ image: CIImage, amount: Double) -> CIImage {
    guard amount > 0.01 else { return image }
    let e = image.extent
    let side = min(e.width, e.height)
    func scaled(_ img: CIImage, _ k: CGFloat) -> CIImage {
      img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: k, y: k)))
    }
    func back(_ img: CIImage, _ k: CGFloat) -> CIImage {
      img.transformed(by: CGAffineTransform(scaleX: 1 / k, y: 1 / k).concatenating(CGAffineTransform(translationX: e.minX, y: e.minY)))
        .cropped(to: e)
    }
    // Skin is found on a blurred, small copy, so grain and pores don't break it up.
    let quarter = scaled(image.clampedToExtent(), 0.25)
    let mask = back(
      quarter
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: side * 0.001])
        .applyingFilter("CIColorCube", parameters: ["inputCubeDimension": 32, "inputCubeData": skinCube])
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: side * 0.0015])
        .applyingFilter(
          "CIColorMatrix",
          parameters: [
            "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: amount, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: amount, w: 0),
          ]),
      0.25)
    let soft = back(
      scaled(image.clampedToExtent(), 0.5)
        .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: side * (0.002 + 0.007 * amount)])
        .applyingFilter("CIColorControls", parameters: [kCIInputBrightnessKey: 0.025 * amount]),
      0.5)
    return soft.applyingFilter(
      "CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask]
    ).cropped(to: e)
  }

  // MARK: Suggestions from one frame

  /// Settings that improve the picture at `atSec` of the video at `url`. With `face`, also
  /// brightens a face that sits too dark.
  static func suggest(url: URL, atSec: Double, face: Bool) async throws -> ComposerAdjust {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 960, height: 960)
    generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
    generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
    let cg: CGImage
    if #available(iOS 16.0, macOS 13.0, *) {
      cg = try await generator.image(at: CMTime(seconds: max(0, atSec), preferredTimescale: 600)).image
    } else {
      cg = try generator.copyCGImage(at: CMTime(seconds: max(0, atSec), preferredTimescale: 600), actualTime: nil)
    }
    return suggest(image: CIImage(cgImage: cg), cgImage: cg, face: face)
  }

  static func suggest(image: CIImage, cgImage: CGImage?, face: Bool) -> ComposerAdjust {
    var a = ComposerAdjust()
    // Apple's own automatic adjustments for this picture, as far as our settings can follow them.
    for filter in image.autoAdjustmentFilters(options: [.redEye: false]) {
      switch filter.name {
      case "CIVibrance":
        a.vibrance = min(0.6, max(0, (filter.value(forKey: "inputAmount") as? Double) ?? 0))
      case "CIHighlightShadowAdjust":
        a.shadows = min(0.7, max(0, (filter.value(forKey: "inputShadowAmount") as? Double) ?? 0))
        a.highlights = min(0.7, max(0, 1 - ((filter.value(forKey: "inputHighlightAmount") as? Double) ?? 1)))
      case "CIToneCurve":
        // How far the curve lifts or lowers the midtones.
        if let mid = filter.value(forKey: "inputPoint2") as? CIVector {
          a.brightness = min(0.5, max(-0.5, (Double(mid.y) - Double(mid.x)) * 2))
        }
      default:
        break
      }
    }
    a.sharpen = 0.25
    if face, let cgImage, let rect = largestFace(cgImage) {
      let box = CGRect(
        x: rect.minX * image.extent.width, y: rect.minY * image.extent.height,
        width: rect.width * image.extent.width, height: rect.height * image.extent.height)
      let lum = averageLuminance(image, in: box)
      if lum < 0.5 {
        let lack = 0.5 - lum
        a.shadows = min(0.8, max(a.shadows, lack * 2))
        a.brightness = min(0.6, a.brightness + lack * 0.9)
      } else if lum > 0.78 {
        a.highlights = min(0.8, max(a.highlights, (lum - 0.78) * 3))
      }
    }
    return a
  }

  /// The biggest face, normalized with the origin bottom-left (Vision's convention).
  static func largestFace(_ image: CGImage) -> CGRect? {
    let request = VNDetectFaceRectanglesRequest()
    try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return request.results?.max(by: { $0.boundingBox.width * $0.boundingBox.height < $1.boundingBox.width * $1.boundingBox.height })?
      .boundingBox
  }

  static let context = CIContext(options: [.workingColorSpace: NSNull()])

  static func averageLuminance(_ image: CIImage, in rect: CGRect) -> Double {
    let avg = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
    var px = [UInt8](repeating: 0, count: 4)
    context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
    return (0.299 * Double(px[0]) + 0.587 * Double(px[1]) + 0.114 * Double(px[2])) / 255
  }
}
