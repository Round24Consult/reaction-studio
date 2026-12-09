// Translates captions with Apple's on-device translation (iOS 26 and later, languages
// downloaded on the device). Nothing leaves the iPhone.

import Foundation
import NaturalLanguage

#if canImport(Translation)
  import Translation
#endif

public enum CaptionTranslatorError: LocalizedError {
  case needsDownload(String)
  case unsupported
  case unavailable
  case failed(String)

  public var errorDescription: String? {
    switch self {
    case .needsDownload(let name):
      return "Download \(name) for translation first: iPhone Settings → Apps → Translate → Downloaded Languages."
    case .unsupported: return "This iPhone can't translate between these languages."
    case .unavailable: return "Translating on the iPhone needs iOS 26 or later."
    case .failed(let why): return why
    }
  }
}

public enum CaptionTranslator {
  /// The language the texts are in, as a BCP-47 code ("en"), or nil when unsure.
  public static func detect(_ texts: [String]) -> String? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(texts.joined(separator: " "))
    return recognizer.dominantLanguage?.rawValue
  }

  /// `texts` in the language `to` (a BCP-47 code such as "es"), in the same order.
  public static func translate(_ texts: [String], from: String?, to: String) async throws -> [String] {
    guard !texts.isEmpty else { return [] }
    let fromCode = from ?? detect(texts) ?? "en"
    #if canImport(Translation)
      if #available(iOS 26.0, macOS 26.0, *) {
        let source = Locale.Language(identifier: fromCode)
        let target = Locale.Language(identifier: to)
        switch await LanguageAvailability().status(from: source, to: target) {
        case .installed: break
        case .supported:
          let name = Locale.current.localizedString(forLanguageCode: to) ?? to
          throw CaptionTranslatorError.needsDownload(name)
        case .unsupported: throw CaptionTranslatorError.unsupported
        @unknown default: throw CaptionTranslatorError.unsupported
        }
        let session = TranslationSession(installedSource: source, target: target)
        do {
          let requests = texts.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: "\($0.offset)")
          }
          let responses = try await session.translations(from: requests)
          var out = texts
          for r in responses {
            if let id = r.clientIdentifier, let i = Int(id), i < out.count { out[i] = r.targetText }
          }
          return out
        } catch {
          throw CaptionTranslatorError.failed("The captions couldn't be translated: \(error.localizedDescription)")
        }
      }
    #endif
    throw CaptionTranslatorError.unavailable
  }
}
