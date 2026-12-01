// TouchBarQuota — shows Claude Code usage (rate-limit windows, context, cost)
// in the Mac Touch Bar's Control Strip. Tap the item for a detailed view.
//
// It reads <dir>/status.json, written by the touchbar-quota mod, and refreshes
// once a second. One instance at a time (flock on <dir>/helper.lock).
//
// The Control Strip and system-modal Touch Bar use private AppKit/DFRFoundation
// calls (the ones MTMR and Pock use), looked up at runtime: nothing to link.

import AppKit
import Darwin

// MARK: - Paths, single instance

let dir = CommandLine.arguments.count > 1
  ? CommandLine.arguments[1]
  : NSHomeDirectory() + "/.claude/touchbar-quota"
let statusPath = dir + "/status.json"

try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
let lockFd = open(dir + "/helper.lock", O_CREAT | O_RDWR, 0o644)
if lockFd < 0 || flock(lockFd, LOCK_EX | LOCK_NB) != 0 {
  print("touchbar-quota: another instance is running")
  exit(0)
}

// MARK: - Private API bridges

private let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_LAZY)

private func setControlStripPresence(_ id: NSTouchBarItem.Identifier, _ present: Bool) {
  typealias Fn = @convention(c) (CFString, Bool) -> Void
  guard let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
  unsafeBitCast(sym, to: Fn.self)(id.rawValue as CFString, present)
}

private func showCloseBoxWhenFrontMost(_ flag: Bool) {
  typealias Fn = @convention(c) (Bool) -> Void
  guard let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
  unsafeBitCast(sym, to: Fn.self)(flag)
}

private func addSystemTrayItem(_ item: NSTouchBarItem) {
  let sel = NSSelectorFromString("addSystemTrayItem:")
  if NSTouchBarItem.responds(to: sel) { _ = (NSTouchBarItem.self as AnyObject).perform(sel, with: item) }
}

private func removeSystemTrayItem(_ item: NSTouchBarItem) {
  let sel = NSSelectorFromString("removeSystemTrayItem:")
  if NSTouchBarItem.responds(to: sel) { _ = (NSTouchBarItem.self as AnyObject).perform(sel, with: item) }
}

// placement 1 covers the whole bar, Control Strip included.
private func presentSystemModal(_ bar: NSTouchBar, trayId: NSTouchBarItem.Identifier) {
  let fullSel = NSSelectorFromString("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:")
  if let method = class_getClassMethod(NSTouchBar.self, fullSel) {
    typealias Fn = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString) -> Void
    unsafeBitCast(method_getImplementation(method), to: Fn.self)(NSTouchBar.self, fullSel, bar, 1, trayId.rawValue as NSString)
    return
  }
  for name in ["presentSystemModalTouchBar:systemTrayItemIdentifier:",
               "presentSystemModalFunctionBar:systemTrayItemIdentifier:"] {
    let sel = NSSelectorFromString(name)
    if NSTouchBar.responds(to: sel) {
      _ = (NSTouchBar.self as AnyObject).perform(sel, with: bar, with: trayId.rawValue)
      return
    }
  }
}

private func minimizeSystemModal(_ bar: NSTouchBar) {
  for name in ["minimizeSystemModalTouchBar:", "minimizeSystemModalFunctionBar:"] {
    let sel = NSSelectorFromString(name)
    if NSTouchBar.responds(to: sel) {
      _ = (NSTouchBar.self as AnyObject).perform(sel, with: bar)
      return
    }
  }
}

// MARK: - Status

struct Limit: Decodable {
  let kind: String
  let percentUsed: Double
  let resetsAt: String?
}

struct Status: Decodable {
  let updatedAt: Double?
  let rateLimits: [Limit]?
  let contextPercent: Double?
  let costUSD: Double?
  let model: String?

  func limit(_ kind: String) -> Limit? { rateLimits?.first { $0.kind == kind } }
}

func loadStatus() -> Status? {
  guard let data = FileManager.default.contents(atPath: statusPath) else { return nil }
  return try? JSONDecoder().decode(Status.self, from: data)
}

private let isoFrac: ISO8601DateFormatter = {
  let f = ISO8601DateFormatter()
  f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  return f
}()
private let isoPlain = ISO8601DateFormatter()

// MARK: - Strings (French when macOS is, English otherwise; TOUCHBAR_QUOTA_LANG overrides)

struct Strings {
  let fiveHour, sevenDay, spend, context, session, day, reset: String
  static let current: Strings = {
    let lang = ProcessInfo.processInfo.environment["TOUCHBAR_QUOTA_LANG"]
      ?? Locale.preferredLanguages.first ?? "en"
    return lang.hasPrefix("fr")
      ? Strings(fiveHour: "5 h", sevenDay: "7 j", spend: "Budget", context: "Contexte",
                session: "Session", day: "j", reset: "reset")
      : Strings(fiveHour: "5 h", sevenDay: "7 d", spend: "Spend", context: "Context",
                session: "Session", day: "d", reset: "reset")
  }()
}
let L = Strings.current

func resetText(_ iso: String?) -> String? {
  guard let iso, let date = isoFrac.date(from: iso) ?? isoPlain.date(from: iso) else { return nil }
  let s = Int(date.timeIntervalSinceNow)
  if s <= 0 { return L.reset }
  let d = s / 86400, h = (s % 86400) / 3600, m = (s % 3600) / 60
  if d > 0 { return "↻ \(d)\(L.day)\(String(format: "%02d", h))h" }
  if h > 0 { return "↻ \(h)h\(String(format: "%02d", m))" }
  return "↻ \(m) min"
}

func color(for percent: Double?) -> NSColor {
  guard let p = percent else { return .secondaryLabelColor }
  if p >= 90 { return .systemRed }
  if p >= 70 { return .systemOrange }
  return .systemGreen
}

func num(_ p: Double?) -> String { p.map { "\(Int($0.rounded()))" } ?? "—" }

func pct(_ p: Double?) -> String {
  guard let p else { return "—" }
  return p >= 10 || p == p.rounded() ? "\(Int(p.rounded()))%" : String(format: "%.1f%%", p)
}

// MARK: - Meter view (one figure with a fill bar)

final class MeterView: NSView {
  var title = ""
  var value = "—"
  var detail: String?
  var fraction: Double?
  var tint: NSColor = .systemGreen

  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 30) }

  func update(title: String, value: String, detail: String?, fraction: Double?, tint: NSColor) {
    self.title = title; self.value = value; self.detail = detail
    self.fraction = fraction; self.tint = tint
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let r = bounds.insetBy(dx: 1, dy: 2)
    let track = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
    NSColor(white: 1, alpha: 0.10).setFill()
    track.fill()

    if let f = fraction {
      let w = max(0, min(1, f)) * r.width
      if w > 0 {
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        tint.withAlphaComponent(0.55).setFill()
        NSRect(x: r.minX, y: r.minY, width: w, height: r.height).fill()
        NSGraphicsContext.restoreGraphicsState()
      }
    }

    let small: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 11, weight: .medium),
      .foregroundColor: NSColor.white.withAlphaComponent(0.8),
    ]
    let big: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .semibold),
      .foregroundColor: NSColor.white,
    ]
    let t = NSAttributedString(string: title, attributes: small)
    let v = NSAttributedString(string: value, attributes: big)
    let y = { (s: NSAttributedString) in r.midY - s.size().height / 2 }
    t.draw(at: NSPoint(x: r.minX + 8, y: y(t)))
    v.draw(at: NSPoint(x: r.minX + 14 + t.size().width, y: y(v)))
    if let detail {
      let d = NSAttributedString(string: detail, attributes: small)
      d.draw(at: NSPoint(x: r.maxX - 8 - d.size().width, y: y(d)))
    }
  }
}

// MARK: - Controller

final class Controller: NSObject, NSTouchBarDelegate {
  static let trayId = NSTouchBarItem.Identifier("com.claude.mod.touchbar-quota.tray")
  static let mainId = NSTouchBarItem.Identifier("com.claude.mod.touchbar-quota.main")
  // The whole bar's width right of Esc, in points (Control Strip hidden).
  static let contentWidth: CGFloat = {
    let env = ProcessInfo.processInfo.environment["TOUCHBAR_QUOTA_WIDTH"]
    return env.flatMap { Double($0) }.map { CGFloat($0) } ?? 1002
  }()

  let trayItem = NSCustomTouchBarItem(identifier: Controller.trayId)
  let trayButton = NSButton(title: "Claude", target: nil, action: nil)
  let five = MeterView(), seven = MeterView(), context = MeterView(), cost = MeterView()
  lazy var modalBar: NSTouchBar = {
    let bar = NSTouchBar()
    bar.delegate = self
    bar.defaultItemIdentifiers = [Self.mainId]
    return bar
  }()

  private var lastMtime: Date?
  private var status: Status?

  func start() {
    trayButton.target = self
    trayButton.action = #selector(openDetails)
    trayButton.bezelColor = NSColor(white: 0.25, alpha: 1)
    trayItem.view = trayButton
    addSystemTrayItem(trayItem)
    setControlStripPresence(Self.trayId, true)
    showCloseBoxWhenFrontMost(true)

    tick()
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
    // Open straight away, full width.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.openDetails() }
  }

  func stop() {
    setControlStripPresence(Self.trayId, false)
    removeSystemTrayItem(trayItem)
  }

  private(set) var isOpen = false

  @objc func openDetails() {
    refresh()
    presentSystemModal(modalBar, trayId: Self.trayId)
    isOpen = true
  }

  // Minimizing a full-width modal drops the tray item from the Control Strip:
  // put it back, so a tap on it can reopen the view.
  @objc func closeDetails() {
    minimizeSystemModal(modalBar)
    isOpen = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reattachTray() }
  }

  func toggle() { isOpen ? closeDetails() : openDetails() }

  private func reattachTray() {
    setControlStripPresence(Self.trayId, false)
    removeSystemTrayItem(trayItem)
    addSystemTrayItem(trayItem)
    setControlStripPresence(Self.trayId, true)
  }

  private func tick() {
    // The engine that spawned us is gone: leave the Touch Bar clean.
    if getppid() == 1 { stop(); exit(0) }
    let mtime = (try? FileManager.default.attributesOfItem(atPath: statusPath))?[.modificationDate] as? Date
    if mtime != lastMtime {
      lastMtime = mtime
      status = loadStatus()
    }
    refresh()
  }

  private func refresh() {
    let s = status
    let f = s?.limit("five_hour"), w = s?.limit("seven_day"), spend = s?.limit("spend_limit")

    // Control Strip (a narrow slot): "42·18", 5 h · 7 days, coloured by the higher one.
    let compact: String
    let worst: Double?
    if f != nil || w != nil {
      compact = "\(num(f?.percentUsed))·\(num(w?.percentUsed))"
      worst = max(f?.percentUsed ?? 0, w?.percentUsed ?? 0)
    } else if let spend {
      compact = "\(num(spend.percentUsed))%"
      worst = spend.percentUsed
    } else if let c = s?.contextPercent {
      compact = "\(num(c))%"
      worst = c
    } else {
      compact = "✳︎"
      worst = nil
    }
    trayButton.attributedTitle = NSAttributedString(string: compact, attributes: [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold),
      .foregroundColor: color(for: worst),
    ])

    five.update(title: L.fiveHour, value: pct(f?.percentUsed), detail: resetText(f?.resetsAt),
                fraction: f.map { $0.percentUsed / 100 }, tint: color(for: f?.percentUsed))
    if let w {
      seven.update(title: L.sevenDay, value: pct(w.percentUsed), detail: resetText(w.resetsAt),
                   fraction: w.percentUsed / 100, tint: color(for: w.percentUsed))
    } else if let spend {
      seven.update(title: L.spend, value: pct(spend.percentUsed), detail: resetText(spend.resetsAt),
                   fraction: spend.percentUsed / 100, tint: color(for: spend.percentUsed))
    } else {
      seven.update(title: L.sevenDay, value: "—", detail: nil, fraction: nil, tint: .secondaryLabelColor)
    }
    context.update(title: L.context, value: pct(s?.contextPercent), detail: nil,
                   fraction: s?.contextPercent.map { $0 / 100 }, tint: color(for: s?.contextPercent))
    cost.update(title: L.session, value: s?.costUSD.map { String(format: "$%.2f", $0) } ?? "—",
                detail: nil, fraction: nil, tint: .secondaryLabelColor)
  }

  func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
    guard id == Self.mainId else { return nil }
    let title = NSButton(title: "✳︎ Claude", target: self, action: #selector(closeDetails))
    title.bezelColor = NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    title.setContentHuggingPriority(.required, for: .horizontal)

    // Title, then the four meters sharing the rest of the bar equally.
    let stack = NSStackView(views: [title, five, seven, context, cost])
    stack.orientation = .horizontal
    stack.spacing = 6
    stack.distribution = .fill
    for meter in [seven, context, cost] {
      meter.widthAnchor.constraint(equalTo: five.widthAnchor).isActive = true
    }
    stack.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true

    let item = NSCustomTouchBarItem(identifier: id)
    item.view = stack
    return item
  }
}

// MARK: - Main

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller()
controller.start()

var signalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
  signal(sig, SIG_IGN)
  let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
  src.setEventHandler { controller.stop(); exit(0) }
  src.resume()
  signalSources.append(src)
}
// SIGUSR1 opens the full view, SIGUSR2 reduces it, SIGWINCH toggles
// (the mod's /touchbar command sends these).
for (sig, act) in [(SIGUSR1, controller.openDetails), (SIGUSR2, controller.closeDetails), (SIGWINCH, controller.toggle)] {
  signal(sig, SIG_IGN)
  let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
  src.setEventHandler { act() }
  src.resume()
  signalSources.append(src)
}

app.run()
