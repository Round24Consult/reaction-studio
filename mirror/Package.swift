// swift-tools-version: 5.9
// The Mac side of RV24's screen mirroring: captures the screen and sends it to the iPhone app.

import PackageDescription

let package = Package(
  name: "rv24-mirror",
  platforms: [.macOS(.v14)],
  targets: [
    // MirrorWire.swift is a link to the iPhone plugin's copy, so both sides share one wire format.
    .executableTarget(name: "rv24-mirror", path: "Sources/rv24-mirror")
  ]
)
