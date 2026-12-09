// Effects over the whole frame (flash, shake, zoom punch, glitch, blur, black and white,
// vignette, pulse) and the move across each cut. Pure Core Image, drawn per frame, so the
// preview and the export match.

import CoreImage
import Foundation

enum FrameEffects {
  /// `image` with the effects active at `takeTime` and any transition around `outputTime`.
  static func apply(
    _ image: CIImage, look: ComposerLook, takeTime: Double, outputTime: Double, cuts: [Double], size: CGSize
  ) -> CIImage {
    let rect = CGRect(origin: .zero, size: size)
    var out = image
    for effect in look.effects where takeTime >= effect.start && takeTime < effect.end && effect.end > effect.start {
      let length = effect.end - effect.start
      let u = (takeTime - effect.start) / length
      // Short fades at both ends, so constant effects don't pop in and out.
      let edge = min(1, (takeTime - effect.start) / min(0.08, length / 2), (effect.end - takeTime) / min(0.08, length / 2))
      out = applyEffect(effect.kind, CGFloat(max(0, min(1, effect.intensity))), u: u, edge: CGFloat(edge),
                        t: takeTime - effect.start, to: out, rect: rect)
    }
    if look.transition != .none, look.transitionDuration > 0.01 {
      let half = look.transitionDuration / 2
      if let cut = cuts.min(by: { abs($0 - outputTime) < abs($1 - outputTime) }), abs(cut - outputTime) < half {
        let v = CGFloat(1 - abs(outputTime - cut) / half)
        out = applyTransition(look.transition, v: v, t: outputTime, to: out, rect: rect)
      }
    }
    return out.cropped(to: rect)
  }

  static func applyEffect(
    _ kind: ComposerEffect.Kind, _ amount: CGFloat, u: Double, edge: CGFloat, t: Double, to image: CIImage,
    rect: CGRect
  ) -> CIImage {
    switch kind {
    case .flash:
      // Bright at once, then fading out.
      let a = amount * CGFloat(exp(-5 * u)) * min(1, edge * 4)
      return tint(image, white: true, alpha: a, rect: rect)
    case .shake:
      let a = amount * edge * 0.025 * rect.width
      let dx = a * CGFloat((sin(t * 53) + 0.5 * sin(t * 31)) / 1.5)
      let dy = a * CGFloat((sin(t * 47 + 1) + 0.5 * sin(t * 29)) / 1.5)
      return zoom(image, scale: 1 + 2.2 * a / rect.width, rect: rect)
        .transformed(by: CGAffineTransform(translationX: dx, y: dy))
    case .zoomPunch:
      // In fast, then easing back out.
      let e = u < 0.15 ? u / 0.15 : 1 - pow((u - 0.15) / 0.85, 2)
      return zoom(image, scale: 1 + 0.16 * amount * CGFloat(max(0, e)), rect: rect)
    case .glitch:
      let jitter = CGFloat(sin(t * 97) > 0 ? 1 : -1) * CGFloat(abs(sin(t * 13)))
      return rgbSplit(image, dx: (6 + 16 * amount) * jitter * edge, rect: rect)
    case .blur:
      return blur(image, radius: 16 * amount * edge, rect: rect)
    case .mono:
      return image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - amount * edge])
    case .vignette:
      return image.applyingFilter(
        "CIVignetteEffect",
        parameters: [
          kCIInputCenterKey: CIVector(x: rect.midX, y: rect.midY),
          kCIInputRadiusKey: 0.55 * hypot(rect.width, rect.height) / 2,
          kCIInputIntensityKey: amount * edge,
          "inputFalloff": 0.6,
        ])
    case .pulse:
      let beat = max(0, sin(t * .pi * 4))
      return image.applyingFilter(
        "CIColorControls", parameters: [kCIInputBrightnessKey: 0.14 * amount * edge * CGFloat(beat * beat)])
    }
  }

  /// `v` is 1 at the cut and 0 at the transition's ends.
  static func applyTransition(_ kind: ComposerTransition, v: CGFloat, t: Double, to image: CIImage, rect: CGRect)
    -> CIImage
  {
    switch kind {
    case .none: return image
    case .flash: return tint(image, white: true, alpha: pow(v, 1.5), rect: rect)
    case .fadeBlack: return tint(image, white: false, alpha: v, rect: rect)
    case .zoom: return zoom(image, scale: 1 + 0.2 * v * v, rect: rect)
    case .blur:
      let moved = image.clampedToExtent()
        .applyingFilter("CIMotionBlur", parameters: [kCIInputRadiusKey: 40 * v, kCIInputAngleKey: 0])
        .cropped(to: rect)
      return blur(moved, radius: 10 * v, rect: rect)
    case .glitch:
      let jitter = CGFloat(sin(t * 97) > 0 ? 1 : -1)
      return rgbSplit(image, dx: 26 * v * jitter, rect: rect)
    }
  }

  // MARK: Building blocks

  static func tint(_ image: CIImage, white: Bool, alpha: CGFloat, rect: CGRect) -> CIImage {
    guard alpha > 0.001 else { return image }
    let w: CGFloat = white ? 1 : 0
    return CIImage(color: CIColor(red: w, green: w, blue: w, alpha: min(1, alpha))).cropped(to: rect)
      .composited(over: image)
  }

  static func zoom(_ image: CIImage, scale: CGFloat, rect: CGRect) -> CIImage {
    guard abs(scale - 1) > 0.0005 else { return image }
    let t = CGAffineTransform(translationX: -rect.midX, y: -rect.midY)
      .concatenating(CGAffineTransform(scaleX: scale, y: scale))
      .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY))
    return image.transformed(by: t).cropped(to: rect)
  }

  static func blur(_ image: CIImage, radius: CGFloat, rect: CGRect) -> CIImage {
    guard radius > 0.3 else { return image }
    return image.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
      .cropped(to: rect)
  }

  /// Red shifted one way and blue the other, the "broken screen" look.
  static func rgbSplit(_ image: CIImage, dx: CGFloat, rect: CGRect) -> CIImage {
    guard abs(dx) > 0.5 else { return image }
    let clamped = image.clampedToExtent()
    func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, shift: CGFloat) -> CIImage {
      clamped.applyingFilter(
        "CIColorMatrix",
        parameters: [
          "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
          "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
          "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
          "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]
      ).transformed(by: CGAffineTransform(translationX: shift, y: 0))
    }
    let red = channel(1, 0, 0, shift: dx)
    let green = channel(0, 1, 0, shift: 0)
    let blue = channel(0, 0, 1, shift: -dx)
    return red.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: green])
      .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: blue])
      .cropped(to: rect)
  }
}
