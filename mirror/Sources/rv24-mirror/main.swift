// rv24-mirror: sends this Mac's screen (or one window) to the RV24 app on an iPhone, over the
// USB cable or the local Wi-Fi, for split-screen tutorials.

import AppKit

struct Options {
  var window: String?
  var display = 1
  var fps = 30
  var maxSide = 1920
  var megabits = 8

  static let usage = """
    Usage: rv24-mirror [--window NAME] [--display N] [--fps N] [--max PIXELS] [--bitrate MBPS]

      --window NAME   send one window: an app name or part of a window title ("Google Chrome")
      --display N     send display N (default 1, the main display)
      --fps N         frames per second, up to 60 (default 30)
      --max PIXELS    longest side of the picture (default 1920)
      --bitrate MBPS  video bitrate in megabits per second (default 8)

    Open RV24 on the iPhone, tap New reaction > Mirror your computer screen, and connect the
    iPhone by cable or use the same Wi-Fi as this Mac.
    """

  static func parse(_ arguments: [String]) -> Options {
    var options = Options()
    var i = 1
    func value() -> String {
      i += 1
      guard i < arguments.count else {
        print(usage)
        exit(2)
      }
      return arguments[i]
    }
    while i < arguments.count {
      switch arguments[i] {
      case "--window": options.window = value()
      case "--display": options.display = Int(value()) ?? 1
      case "--fps": options.fps = min(60, max(5, Int(value()) ?? 30))
      case "--max": options.maxSide = min(3840, max(640, Int(value()) ?? 1920))
      case "--bitrate": options.megabits = min(40, max(1, Int(value()) ?? 8))
      case "-h", "--help":
        print(usage)
        exit(0)
      default:
        print("Unknown option \(arguments[i])\n\n\(usage)")
        exit(2)
      }
      i += 1
    }
    if let window = options.window, window.trimmingCharacters(in: .whitespaces).isEmpty {
      options.window = nil
    }
    return options
  }
}

let options = Options.parse(CommandLine.arguments)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
MenuBar.shared = MenuBar()
let capture = ScreenCapture()
let encoder = H264Encoder(bitrate: options.megabits * 1_000_000, fps: options.fps)
var sender: Sender?

capture.onPicture = { picture, time in encoder.encode(picture, timeMicros: time) }
capture.onStop = { error in
  fail("Screen capture stopped: \(error?.localizedDescription ?? "unknown reason")")
}

Task {
  do {
    let target = try await capture.start(
      window: options.window, display: options.display, maxSide: options.maxSide, fps: options.fps)
    log("Sending \(target.description) at \(target.width)x\(target.height), up to \(options.fps) fps.")
    DispatchQueue.main.async {
      MenuBar.shared?.show(source: "Sending \(target.description), \(target.width)×\(target.height)")
    }
    let name = Host.current().localizedName ?? "Mac"
    sender = Sender(
      hello: MirrorWire.Hello(name: name, width: target.width, height: target.height),
      encoder: encoder, capture: capture)
    sender?.run()
  } catch {
    fail(error.localizedDescription)
  }
}

signal(SIGINT) { _ in
  print("")
  exit(0)
}

app.run()
