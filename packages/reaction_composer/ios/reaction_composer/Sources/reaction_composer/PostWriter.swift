// Writes a post's title, caption and hashtags from what was said, with Apple's on-device
// language model (Apple Intelligence, iOS 26 and later). Nothing leaves the device.

import Foundation

#if canImport(FoundationModels)
  import FoundationModels
#endif

public struct PostDraft {
  public let title: String
  public let caption: String
  public let hashtags: [String]
}

public enum PostWriterError: LocalizedError {
  /// Why the on-device model can't be used: unsupportedOS, notEligible, notEnabled, notReady.
  case unavailable(String)
  case failed(String)

  public var errorDescription: String? {
    switch self {
    case .unavailable(let why):
      switch why {
      case "notEnabled": return "Turn on Apple Intelligence in Settings to write posts on this iPhone."
      case "notReady": return "Apple Intelligence is still getting ready on this iPhone. Try again later."
      case "notEligible": return "This iPhone can't run Apple Intelligence."
      default: return "Writing posts on this iPhone needs iOS 26 or later."
      }
    case .failed(let why): return why
    }
  }
}

#if canImport(FoundationModels)
  @available(iOS 26.0, macOS 26.0, *)
  @Generable
  struct GeneratedPost {
    @Guide(description: "A short, catchy title for the video, at most 60 characters, no hashtags")
    var title: String
    @Guide(
      description:
        "A one or two sentence caption in the speaker's own voice that makes people want to watch, no hashtags")
    var caption: String
    @Guide(description: "Three to six relevant hashtags, each a single word without the # sign")
    var hashtags: [String]
  }
#endif

public enum PostWriter {
  /// Whether the on-device model can write now: "available", or why not (see
  /// `PostWriterError.unavailable`).
  public static func status() -> String {
    #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *) {
        switch SystemLanguageModel.default.availability {
        case .available: return "available"
        case .unavailable(.deviceNotEligible): return "notEligible"
        case .unavailable(.appleIntelligenceNotEnabled): return "notEnabled"
        case .unavailable(.modelNotReady): return "notReady"
        case .unavailable: return "notReady"
        }
      }
    #endif
    return "unsupportedOS"
  }

  /// The on-device model reads at most this many words of the transcript (its context is small).
  static let maxWords = 600

  /// A title, caption and hashtags for a video called `videoTitle` in which the speaker says
  /// `transcript`.
  public static func write(transcript: String, videoTitle: String) async throws -> PostDraft {
    let state = status()
    guard state == "available" else { throw PostWriterError.unavailable(state) }
    #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, *) {
        let words = transcript.split(whereSeparator: \.isWhitespace)
        let said = words.prefix(maxWords).joined(separator: " ")
        let session = LanguageModelSession(
          instructions: """
            You write social media posts for short reaction videos. Match the speaker's tone and \
            language. Be specific to what they said; never invent facts. Keep it natural, not salesy.
            """)
        let prompt = """
          The video is called "\(videoTitle)". This is what the creator says in it\
          \(words.count > maxWords ? " (the start)" : ""):

          \(said.isEmpty ? "(nothing was said)" : said)

          Write the post.
          """
        do {
          let response = try await session.respond(to: prompt, generating: GeneratedPost.self)
          let post = response.content
          return PostDraft(
            title: post.title.trimmingCharacters(in: .whitespacesAndNewlines),
            caption: post.caption.trimmingCharacters(in: .whitespacesAndNewlines),
            hashtags: post.hashtags)
        } catch {
          throw PostWriterError.failed("Apple Intelligence couldn't write this post: \(error.localizedDescription)")
        }
      }
    #endif
    throw PostWriterError.unavailable("unsupportedOS")
  }
}
