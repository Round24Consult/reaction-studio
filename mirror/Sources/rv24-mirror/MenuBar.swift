// The menu bar icon. Opened from Finder the helper has no terminal, so the icon is where you see
// what it is doing and quit it. Run from a terminal (`make mirror`) it shows the same status.

import AppKit

final class MenuBar {
  static var shared: MenuBar?

  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let statusLine = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
  private let sourceLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

  init() {
    let image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "RV24 Mirror")
    image?.isTemplate = true
    item.button?.image = image
    item.button?.toolTip = "RV24 Mirror"

    let menu = NSMenu()
    menu.addItem(NSMenuItem(title: "RV24 Mirror", action: nil, keyEquivalent: ""))
    menu.addItem(statusLine)
    sourceLine.isHidden = true
    menu.addItem(sourceLine)
    menu.addItem(.separator())
    menu.addItem(NSMenuItem(title: "Quit RV24 Mirror", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    item.menu = menu
  }

  func show(status: String) { statusLine.title = status }

  func show(source: String) {
    sourceLine.title = source
    sourceLine.isHidden = false
  }
}

/// Shows a short status in the menu bar icon's menu.
func status(_ text: String) {
  DispatchQueue.main.async { MenuBar.shared?.show(status: text) }
}

/// Reports a problem that stops the helper, then quits. Without a terminal to print to, the
/// message appears in an alert.
func fail(_ message: String) {
  print(message)
  fflush(stdout)
  guard isatty(STDOUT_FILENO) == 0 else { exit(1) }
  DispatchQueue.main.async {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "RV24 Mirror stopped"
    alert.informativeText = message
    alert.addButton(withTitle: "Quit")
    alert.runModal()
    exit(1)
  }
}
