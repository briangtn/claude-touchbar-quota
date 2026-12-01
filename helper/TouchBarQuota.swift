// TouchBarQuota — shows Claude Code usage (rate-limit windows, context) on the
// Mac Touch Bar, starts a new conversation, and answers Claude's questions.
//
// Files in <dir>, shared with the touchbar-quota mod:
//   status.json    the figures, written by the mod at each measure (read here)
//   question.json  a question Claude is asking, written by the mod (read here)
//   inbox.json     what the person tapped: an answer or New session (written here)
// One instance at a time (flock on <dir>/helper.lock).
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
let questionPath = dir + "/question.json"
let inboxPath = dir + "/inbox.json"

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

private func callModal(_ names: [String], _ bar: NSTouchBar) {
  for name in names {
    let sel = NSSelectorFromString(name)
    if NSTouchBar.responds(to: sel) {
      _ = (NSTouchBar.self as AnyObject).perform(sel, with: bar)
      return
    }
  }
}

private func minimizeSystemModal(_ bar: NSTouchBar) {
  callModal(["minimizeSystemModalTouchBar:", "minimizeSystemModalFunctionBar:"], bar)
}

private func dismissSystemModal(_ bar: NSTouchBar) {
  callModal(["dismissSystemModalTouchBar:", "dismissSystemModalFunctionBar:"], bar)
}

// MARK: - Files

struct Limit: Decodable {
  let kind: String
  let percentUsed: Double
  let resetsAt: String?
}

struct Status: Decodable {
  let updatedAt: Double?
  let sessionId: String?
  let rateLimits: [Limit]?
  let contextPercent: Double?
  let costUSD: Double?
  // "open": the desktop app, one tap opens a new session here; "clear": the
  // terminal, two taps and the mod runs /clear. Absent from older mods.
  let newSession: String?
  // The folder the new session opens in; nil for none.
  let folder: String?

  func limit(_ kind: String) -> Limit? { rateLimits?.first { $0.kind == kind } }
}

struct Question: Decodable {
  let question: String
  let header: String
  let multiSelect: Bool?
  let options: [String]
}

struct QuestionSet: Decodable {
  let id: String?
  let sessionId: String?
  let questions: [Question]?
}

func readJSON<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
  guard let data = FileManager.default.contents(atPath: path) else { return nil }
  return try? JSONDecoder().decode(T.self, from: data)
}

func mtime(_ path: String) -> Date? {
  (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
}

// What the person tapped, for the mod of the session it names.
func writeInbox(_ fields: [String: Any]) {
  var entry = fields
  entry["seq"] = (Date().timeIntervalSince1970 * 1000).rounded()
  guard let data = try? JSONSerialization.data(withJSONObject: entry) else { return }
  try? data.write(to: URL(fileURLWithPath: inboxPath), options: .atomic)
}

private let isoFrac: ISO8601DateFormatter = {
  let f = ISO8601DateFormatter()
  f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  return f
}()
private let isoPlain = ISO8601DateFormatter()

// MARK: - Strings (French when macOS is, English otherwise; TOUCHBAR_QUOTA_LANG overrides)

struct Strings {
  let fiveHour, sevenDay, spend, context, day, reset, newSession, confirm, opening, ok: String
  static let current: Strings = {
    let lang = ProcessInfo.processInfo.environment["TOUCHBAR_QUOTA_LANG"]
      ?? Locale.preferredLanguages.first ?? "en"
    return lang.hasPrefix("fr")
      ? Strings(fiveHour: "5 h", sevenDay: "7 j", spend: "Budget", context: "Contexte", day: "j",
                reset: "reset", newSession: "＋ Nouvelle session", confirm: "Retoucher pour /clear",
                opening: "Ouverture…", ok: "Valider")
      : Strings(fiveHour: "5 h", sevenDay: "7 d", spend: "Spend", context: "Context", day: "d",
                reset: "reset", newSession: "＋ New session", confirm: "Tap again to /clear",
                opening: "Opening…", ok: "Done")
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

let claudeOrange = NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1)
let quietGray = NSColor(white: 0.22, alpha: 1)

func button(_ title: String, _ target: AnyObject, _ action: Selector, bezel: NSColor = quietGray) -> NSButton {
  let b = NSButton(title: title, target: target, action: action)
  b.bezelColor = bezel
  b.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
  return b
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
  static let questionId = NSTouchBarItem.Identifier("com.claude.mod.touchbar-quota.question")
  // The whole bar's width right of Esc, in points (Control Strip hidden).
  static let contentWidth: CGFloat = {
    let env = ProcessInfo.processInfo.environment["TOUCHBAR_QUOTA_WIDTH"]
    return env.flatMap { Double($0) }.map { CGFloat($0) } ?? 1002
  }()

  let trayItem = NSCustomTouchBarItem(identifier: Controller.trayId)
  let trayButton = NSButton(title: "Claude", target: nil, action: nil)
  let five = MeterView(), seven = MeterView(), context = MeterView()
  lazy var newSession = button(L.newSession, self, #selector(newSessionTapped))
  let questionHost = NSStackView()

  lazy var modalBar = makeBar(Self.mainId)
  lazy var questionBar = makeBar(Self.questionId)

  private func makeBar(_ id: NSTouchBarItem.Identifier) -> NSTouchBar {
    let bar = NSTouchBar()
    bar.delegate = self
    bar.defaultItemIdentifiers = [id]
    return bar
  }

  private var statusMtime: Date?
  private var questionMtime: Date?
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
    Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    // Open straight away, full width.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
      guard let self, self.asking == nil else { return }
      self.openDetails()
    }
  }

  func stop() {
    setControlStripPresence(Self.trayId, false)
    removeSystemTrayItem(trayItem)
  }

  // MARK: Full view and Control Strip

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

  // MARK: New session: one tap in the desktop app, two taps for /clear

  private var isClearArmed = false

  // An older mod writes no mode: the engine that started us says where we are.
  private var opensSession: Bool {
    if let mode = status?.newSession { return mode == "open" }
    return ProcessInfo.processInfo.environment["CLAUDE_CODE_ENTRYPOINT"] == "claude-desktop"
  }

  // The app's own link for a new Code session (what its Finder service uses).
  private func openNewSessionInApp() {
    var c = URLComponents()
    c.scheme = "claude"
    c.host = "code"
    c.path = "/new"
    c.queryItems = (status?.folder.map { [URLQueryItem(name: "folder", value: $0)] } ?? [])
      + [URLQueryItem(name: "source", value: "desktop_action")]
    if let url = c.url { NSWorkspace.shared.open(url) }
  }

  @objc func newSessionTapped() {
    if opensSession {
      // Opening a session loses nothing: no confirmation, a moment of feedback.
      openNewSessionInApp()
      newSession.title = L.opening
      newSession.bezelColor = claudeOrange
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.disarmClear() }
      return
    }
    guard isClearArmed else {
      isClearArmed = true
      newSession.title = L.confirm
      newSession.bezelColor = .systemRed
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.disarmClear() }
      return
    }
    writeInbox(["action": "clear", "sessionId": status?.sessionId ?? ""])
    disarmClear()
  }

  private func disarmClear() {
    isClearArmed = false
    newSession.title = L.newSession
    newSession.bezelColor = quietGray
  }

  // MARK: Claude's questions

  private var asking: QuestionSet?
  private var askingIndex = 0
  private var answers: [String: String] = [:]
  private var picked: [String] = []
  private var wasOpenBeforeAsking = false
  private var handled = Set<String>()

  private func begin(_ set: QuestionSet) {
    asking = set
    askingIndex = 0
    autoTapped = -1
    answers = [:]
    picked = []
    if !questionBarShown { wasOpenBeforeAsking = isOpen }
    renderQuestion()
    presentSystemModal(questionBar, trayId: Self.trayId)
    questionBarShown = true
  }

  private var questionBarShown = false
  private var autoTapped = -1 // test builds: the step already tapped

  // Back to what was there before the question.
  private func finish() {
    if let id = asking?.id { handled.insert(id) }
    asking = nil
    guard questionBarShown else { return }
    questionBarShown = false
    dismissSystemModal(questionBar)
    if wasOpenBeforeAsking {
      openDetails()
    } else {
      isOpen = false
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.reattachTray() }
    }
  }

  private func renderQuestion() {
    guard let set = asking, let qs = set.questions, askingIndex < qs.count else { return }
    let q = qs[askingIndex]
    questionHost.arrangedSubviews.forEach { $0.removeFromSuperview() }

    let step = qs.count > 1 ? "  \(askingIndex + 1)/\(qs.count)" : ""
    let header = button("✳︎ \(q.header)\(step)", self, #selector(dismissQuestion), bezel: claudeOrange)
    header.setContentHuggingPriority(.required, for: .horizontal)

    let label = NSTextField(wrappingLabelWithString: q.question)
    label.font = .systemFont(ofSize: 11, weight: .regular)
    label.textColor = NSColor.white.withAlphaComponent(0.85)
    label.maximumNumberOfLines = 2
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    label.setContentHuggingPriority(.init(1), for: .horizontal)

    var views: [NSView] = [header, label]
    var options: [NSButton] = []
    for option in q.options {
      let b = button(option, self, #selector(optionTapped(_:)))
      b.identifier = NSUserInterfaceItemIdentifier(option)
      if picked.contains(option) { b.bezelColor = claudeOrange }
      b.setContentHuggingPriority(.required, for: .horizontal)
      b.widthAnchor.constraint(greaterThanOrEqualToConstant: 96).isActive = true
      options.append(b)
    }
    views += options as [NSView]
    if q.multiSelect == true {
      views.append(button("✓ \(L.ok)", self, #selector(confirmPicks), bezel: .systemBlue))
    }
    views.append(button("✕", self, #selector(dismissQuestion)))

    views.forEach { questionHost.addArrangedSubview($0) }

    #if DEBUG
    // Test builds only: TOUCHBAR_QUOTA_TAP="SQLite;Tests,CI" taps those options, one step each.
    let taps = (ProcessInfo.processInfo.environment["TOUCHBAR_QUOTA_TAP"] ?? "").split(separator: ";")
    if askingIndex < taps.count && autoTapped != askingIndex {
      autoTapped = askingIndex
      let wanted = taps[askingIndex].split(separator: ",").map(String.init)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
        for name in wanted { options.first { $0.title == name }?.performClick(nil) }
        if q.multiSelect == true { self?.confirmPicks() }
      }
    }
    #endif
  }

  @objc func optionTapped(_ sender: NSButton) {
    guard let set = asking, let qs = set.questions, askingIndex < qs.count,
          let option = sender.identifier?.rawValue else { return }
    if qs[askingIndex].multiSelect == true {
      if let i = picked.firstIndex(of: option) { picked.remove(at: i) } else { picked.append(option) }
      renderQuestion()
      return
    }
    record(option)
  }

  @objc func confirmPicks() {
    guard !picked.isEmpty, let qs = asking?.questions else { return }
    // Keep the options' own order, comma-separated, as the dialog answers.
    let order = qs[askingIndex].options
    record(picked.sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! }.joined(separator: ", "))
  }

  private func record(_ answer: String) {
    guard let set = asking, let qs = set.questions else { return }
    answers[qs[askingIndex].question] = answer
    askingIndex += 1
    picked = []
    if askingIndex < qs.count {
      renderQuestion()
      return
    }
    writeInbox(["action": "answer", "sessionId": set.sessionId ?? "", "questionId": set.id ?? "", "answers": answers])
    finish()
  }

  // ✕ or the header: leave the question to the dialog on screen.
  @objc func dismissQuestion() { finish() }

  // MARK: Polling

  private func tick() {
    // The engine that spawned us is gone: leave the Touch Bar clean.
    if getppid() == 1 { stop(); exit(0) }

    let sm = mtime(statusPath)
    if sm != statusMtime {
      statusMtime = sm
      status = readJSON(Status.self, statusPath)
    }

    let qm = mtime(questionPath)
    if qm != questionMtime {
      questionMtime = qm
      let set = readJSON(QuestionSet.self, questionPath)
      if let set, let id = set.id, !id.isEmpty, !(set.questions ?? []).isEmpty {
        if id != asking?.id && !handled.contains(id) { begin(set) }
      } else if asking != nil {
        finish() // answered on screen, or the call ended
      }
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
  }

  // MARK: Touch Bar items

  func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
    let item = NSCustomTouchBarItem(identifier: id)
    switch id {
    case Self.mainId:
      let title = button("✳︎ Claude", self, #selector(closeDetails), bezel: claudeOrange)
      title.setContentHuggingPriority(.required, for: .horizontal)

      // Title, then three meters and the New session button sharing the rest.
      let stack = NSStackView(views: [title, five, seven, context, newSession])
      stack.orientation = .horizontal
      stack.spacing = 6
      stack.distribution = .fill
      for view in [seven, context, newSession] as [NSView] {
        view.widthAnchor.constraint(equalTo: five.widthAnchor).isActive = true
      }
      stack.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
      item.view = stack
    case Self.questionId:
      questionHost.orientation = .horizontal
      questionHost.spacing = 6
      questionHost.distribution = .fill
      questionHost.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
      item.view = questionHost
    default:
      return nil
    }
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
