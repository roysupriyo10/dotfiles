// Lightweight native macOS app & command launcher.
// Indexes /Applications, ~/Applications, /System/Applications, and ~/.local/bin.
// Prefix with `!` to run shell commands or search ~/.zsh_history.
// Zero background daemon: launches on demand, exits on Enter / Esc / focus loss.

import AppKit
import Foundation

struct Entry {
    enum Kind: Int { case app = 0, bin = 1, shell = 2, history = 3 }
    let name: String
    let lower: String
    let path: String
    let subtitle: String
    let kind: Kind
}

private let homeURL = FileManager.default.homeDirectoryForCurrentUser
private let freqURL = homeURL.appendingPathComponent(".cache/launcher-freq.json")
private let lockURL = homeURL.appendingPathComponent(".cache/launcher.pid")
private let historyURL = homeURL.appendingPathComponent(".zsh_history")

private func loadFreq() -> [String: Int] {
    guard let data = try? Data(contentsOf: freqURL),
          let dict = try? JSONDecoder().decode([String: Int].self, from: data) else { return [:] }
    return dict
}

private func bumpFreq(_ key: String) {
    var dict = loadFreq()
    dict[key, default: 0] += 1
    try? FileManager.default.createDirectory(at: freqURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(dict) {
        try? data.write(to: freqURL, options: .atomic)
    }
}

private func toggleExistingInstanceIfRunning() -> Bool {
    let myPid = getpid()
    if let text = try? String(contentsOf: lockURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
       let pid = Int32(text), pid != myPid, kill(pid, 0) == 0 {
        kill(pid, SIGTERM)
        try? FileManager.default.removeItem(at: lockURL)
        return true
    }
    try? FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? "\(myPid)\n".write(to: lockURL, atomically: true, encoding: .utf8)
    return false
}

private func cleanupLock() {
    if let text = try? String(contentsOf: lockURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
       Int32(text) == getpid() {
        try? FileManager.default.removeItem(at: lockURL)
    }
}

private func scanEntries() -> [Entry] {
    let fm = FileManager.default
    var entries: [Entry] = []
    var seenApps = Set<String>()

    let appDirs: [(String, String)] = [
        ("/Applications", "/Applications"),
        ("/Applications/Utilities", "/Applications/Utilities"),
        (homeURL.appendingPathComponent("Applications").path, "~/Applications"),
        ("/System/Applications", "System"),
        ("/System/Applications/Utilities", "System Utilities"),
    ]

    for (dir, label) in appDirs {
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
        for item in items where item.hasSuffix(".app") {
            let name = String(item.dropLast(4))
            let key = name.lowercased()
            if seenApps.contains(key) { continue }
            seenApps.insert(key)
            let full = (dir as NSString).appendingPathComponent(item)
            entries.append(Entry(name: name, lower: key, path: full, subtitle: label, kind: .app))
        }
    }

    let binDir = homeURL.appendingPathComponent(".local/bin").path
    if let items = try? fm.contentsOfDirectory(atPath: binDir) {
        var seenBins = Set<String>()
        for item in items where !item.hasPrefix(".") {
            let full = (binDir as NSString).appendingPathComponent(item)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue,
                  fm.isExecutableFile(atPath: full) else { continue }
            let key = item.lowercased()
            if seenBins.contains(key) { continue }
            seenBins.insert(key)
            entries.append(Entry(name: item, lower: key, path: full, subtitle: "~/.local/bin", kind: .bin))
        }
    }

    return entries
}

// Parse ~/.zsh_history (handles EXTENDED_HISTORY `: ts:dur;cmd`, multiline `\`, and invalid UTF-8 bytes).
// Returns unique commands ordered most-recent first.
func parseZshHistory(_ raw: String, limit: Int = 5000) -> [Entry] {
    var logical: [String] = []
    logical.reserveCapacity(4096)
    var current = ""
    var continuing = false

    for rawLine in raw.split(separator: "\n", omittingEmptySubsequences: false) {
        let line = String(rawLine)
        if continuing {
            if line.hasSuffix("\\") {
                current += "\n" + String(line.dropLast())
            } else {
                current += "\n" + line
                logical.append(current)
                current = ""
                continuing = false
            }
            continue
        }
        var cmd = line
        if cmd.hasPrefix(": "), let semi = cmd.firstIndex(of: ";") {
            let meta = cmd[cmd.index(cmd.startIndex, offsetBy: 2)..<semi]
            if meta.contains(":") {
                cmd = String(cmd[cmd.index(after: semi)...])
            }
        }
        if cmd.hasSuffix("\\") {
            current = String(cmd.dropLast())
            continuing = true
        } else if !cmd.isEmpty {
            logical.append(cmd)
        }
    }
    if continuing && !current.isEmpty { logical.append(current) }

    var seen = Set<String>()
    var out: [Entry] = []
    out.reserveCapacity(min(limit, logical.count))
    for cmd in logical.reversed() {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
        seen.insert(trimmed)
        let display = trimmed.replacingOccurrences(of: "\n", with: " ↵ ")
        out.append(Entry(name: display, lower: display.lowercased(), path: trimmed, subtitle: "history", kind: .history))
        if out.count >= limit { break }
    }
    return out
}

private func loadZshHistory() -> [Entry] {
    guard let data = try? Data(contentsOf: historyURL) else { return [] }
    return parseZshHistory(String(decoding: data, as: UTF8.self))
}

private func tokenScore(token: String, target: String) -> Int? {
    if target == token { return 10000 }
    if target.hasPrefix(token) { return 8000 - (target.count - token.count) }

    let words = target.split { !$0.isLetter && !$0.isNumber }
    if words.contains(where: { $0.hasPrefix(token) }) {
        return 6000 - target.count
    }
    if token.count >= 2 && words.count >= token.count {
        let initials = String(words.compactMap { $0.first })
        if initials.hasPrefix(token) { return 5500 - target.count }
    }

    if let range = target.range(of: token) {
        let pos = target.distance(from: target.startIndex, to: range.lowerBound)
        return 4000 - pos * 10 - target.count
    }

    var qi = token.startIndex
    var ti = target.startIndex
    var consecutive = 0
    var bonus = 0
    while qi < token.endIndex && ti < target.endIndex {
        if token[qi] == target[ti] {
            consecutive += 1
            bonus += consecutive * 12
            qi = token.index(after: qi)
        } else {
            consecutive = 0
        }
        ti = target.index(after: ti)
    }
    guard qi == token.endIndex else { return nil }
    return 1000 + bonus - target.count
}

// fzf-style multi-token fuzzy match: space-separated tokens must all match.
func fuzzyScore(query: String, target: String) -> Int? {
    let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard !tokens.isEmpty else { return 0 }
    var total = 0
    for tok in tokens {
        guard let s = tokenScore(token: tok, target: target) else { return nil }
        total += s
    }
    return total
}

private func runShellDetached(_ command: String) {
    let pathPrefix = "/opt/homebrew/bin:/usr/local/bin:\(homeURL.path)/.local/bin"
    let wrapped = "export PATH=\"\(pathPrefix):$PATH\"; \(command)"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-lc", wrapped]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.currentDirectoryURL = homeURL
    try? p.run()
}

private func execute(_ entry: Entry) {
    switch entry.kind {
    case .app:
        bumpFreq(entry.path)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: entry.path), configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
    case .bin:
        bumpFreq(entry.path)
        let escaped = entry.path.replacingOccurrences(of: "'", with: "'\\''")
        runShellDetached("'\(escaped)'")
        NSApp.terminate(nil)
    case .shell, .history:
        let cmd = entry.path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty else { return }
        runShellDetached(cmd)
        NSApp.terminate(nil)
    }
}

// MARK: - UI (Gruvbox Dark / Light matching ~/.config/fzf/themes/{dark,light})

private func hex(_ value: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((value >> 16) & 0xff) / 255.0,
        green: CGFloat((value >> 8) & 0xff) / 255.0,
        blue: CGFloat(value & 0xff) / 255.0,
        alpha: alpha
    )
}

final class Palette {
    static var isDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
    static var bg: NSColor        { isDark ? hex(0x282828, 0.96) : hex(0xfbf1c7, 0.97) }
    static var border: NSColor    { isDark ? hex(0x665c54, 0.85) : hex(0xbdae93, 0.90) }
    static var divider: NSColor   { isDark ? hex(0x665c54, 0.35) : hex(0xbdae93, 0.45) }
    static var fg: NSColor        { isDark ? hex(0xebdbb2) : hex(0x3c3836) }
    static var muted: NSColor     { isDark ? hex(0xa89984) : hex(0x7c6f64) }
    static var selection: NSColor { isDark ? hex(0x3c3836) : hex(0xebdbb2) }
    static var accent: NSColor    { isDark ? hex(0xfabd2f) : hex(0xb57614) }
    static var pointer: NSColor   { isDark ? hex(0xfb4934) : hex(0x9d0006) }
    static var info: NSColor      { isDark ? hex(0x83a598) : hex(0x076678) }
}

final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class ResultsView: NSView {
    override var isFlipped: Bool { true }
    var items: [Entry] = []
    var selected = 0
    var onActivate: ((Int) -> Void)?
    private var iconCache: [String: NSImage] = [:]
    let rowHeight: CGFloat = 40

    private func symbol(_ name: String) -> NSImage {
        let cfg = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg) ?? NSImage()
        img.isTemplate = true
        return img
    }

    private lazy var terminalIcon: NSImage = symbol("terminal")
    private lazy var historyIcon: NSImage = symbol("clock.arrow.circlepath")

    private func icon(for entry: Entry) -> NSImage {
        if let cached = iconCache[entry.path] { return cached }
        let img = NSWorkspace.shared.icon(forFile: entry.path)
        img.size = NSSize(width: 24, height: 24)
        iconCache[entry.path] = img
        return img
    }

    private func drawTinted(_ base: NSImage, tint: NSColor, in rect: NSRect) {
        guard let copy = base.copy() as? NSImage else { return }
        copy.lockFocus()
        tint.set()
        NSRect(origin: .zero, size: copy.size).fill(using: .sourceAtop)
        copy.unlockFocus()
        copy.draw(in: rect)
    }

    override func draw(_ dirtyRect: NSRect) {
        for (i, item) in items.enumerated() {
            let y = CGFloat(i) * rowHeight
            let rowRect = NSRect(x: 8, y: y + 2, width: bounds.width - 16, height: rowHeight - 4)
            if i == selected {
                Palette.selection.setFill()
                NSBezierPath(roundedRect: rowRect, xRadius: 8, yRadius: 8).fill()
                Palette.pointer.setFill()
                NSBezierPath(roundedRect: NSRect(x: 11, y: y + 10, width: 3, height: rowHeight - 20), xRadius: 1.5, yRadius: 1.5).fill()
            }

            switch item.kind {
            case .app:
                icon(for: item).draw(in: NSRect(x: 22, y: y + 8, width: 24, height: 24))
            case .bin:
                drawTinted(terminalIcon, tint: Palette.muted, in: NSRect(x: 24, y: y + 11, width: 18, height: 18))
            case .shell:
                drawTinted(terminalIcon, tint: Palette.accent, in: NSRect(x: 24, y: y + 11, width: 18, height: 18))
            case .history:
                drawTinted(historyIcon, tint: Palette.info, in: NSRect(x: 24, y: y + 11, width: 18, height: 18))
            }

            let isCommand = item.kind == .shell || item.kind == .history
            let titleFont: NSFont = isCommand
                ? .monospacedSystemFont(ofSize: 13, weight: i == selected ? .semibold : .regular)
                : .systemFont(ofSize: 14, weight: i == selected ? .semibold : .regular)
            let titleColor = item.kind == .shell ? Palette.accent : Palette.fg
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: Palette.muted,
            ]

            let subStr = item.subtitle as NSString
            let subSize = subStr.size(withAttributes: subAttrs)
            let subX = bounds.width - 20 - subSize.width
            subStr.draw(at: NSPoint(x: subX, y: y + (rowHeight - subSize.height) / 2), withAttributes: subAttrs)

            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: titleColor,
                .paragraphStyle: para,
            ]
            let titleRect = NSRect(x: 56, y: y + (isCommand ? 12 : 11), width: max(60, subX - 68), height: 20)
            (item.name as NSString).draw(in: titleRect, withAttributes: titleAttrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let idx = Int(pt.y / rowHeight)
        guard idx >= 0 && idx < items.count else { return }
        selected = idx
        needsDisplay = true
        onActivate?(idx)
    }
}

final class LauncherApp: NSObject, NSApplicationDelegate, NSTextFieldDelegate {
    private let width: CGFloat = 640
    private let headerHeight: CGFloat = 54
    private let maxRows = 8

    private var allEntries: [Entry] = []
    private var historyEntries: [Entry]?
    private var freq: [String: Int] = [:]
    private var panel: LauncherPanel!
    private var container: NSView!
    private var field: NSTextField!
    private var divider: NSView!
    private var results: ResultsView!
    private var topY: CGFloat = 0
    private var keyMonitor: Any?
    private var termSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ n: Notification) {
        allEntries = scanEntries()
        freq = loadFreq()
        buildWindow()
        updateResults("")
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == .control, let ch = event.charactersIgnoringModifiers?.lowercased() {
                switch ch {
                case "j", "n": self.moveSelection(1); return nil
                case "k", "p": self.moveSelection(-1); return nil
                case "y":      self.activate(); return nil
                case "c", "e": NSApp.terminate(nil); return nil
                case "u":
                    self.field.stringValue = ""
                    self.updateResults("")
                    return nil
                case "w":
                    if let editor = self.field.currentEditor() {
                        editor.deleteWordBackward(nil)
                        self.updateResults(self.field.stringValue)
                    }
                    return nil
                case "l":
                    self.fillSelectedHistory()
                    return nil
                default: break
                }
            }
            return event
        }
        signal(SIGTERM, SIG_IGN)
        let sig = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sig.setEventHandler { NSApp.terminate(nil) }
        sig.resume()
        termSource = sig
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func applicationDidResignActive(_ n: Notification) {
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ n: Notification) {
        cleanupLock()
    }

    private func buildWindow() {
        let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)!
        let vis = screen.visibleFrame
        let x = round(vis.midX - width / 2)
        topY = round(vis.minY + vis.height * 0.72)

        panel = LauncherPanel(
            contentRect: NSRect(x: x, y: topY - headerHeight, width: width, height: headerHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        container = NSView(frame: panel.contentView!.bounds)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.cornerRadius = 14
        container.layer?.masksToBounds = true
        container.layer?.backgroundColor = Palette.bg.cgColor
        container.layer?.borderWidth = 1
        container.layer?.borderColor = Palette.border.cgColor
        panel.contentView = container

        field = NSTextField(frame: NSRect(x: 18, y: 12, width: width - 36, height: 30))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 19, weight: .regular)
        field.textColor = Palette.fg
        field.placeholderAttributedString = NSAttributedString(
            string: "Open app or !command…",
            attributes: [.foregroundColor: Palette.muted, .font: NSFont.systemFont(ofSize: 19, weight: .regular)]
        )
        field.delegate = self
        container.addSubview(field)

        divider = NSView(frame: NSRect(x: 12, y: 0, width: width - 24, height: 1))
        divider.wantsLayer = true
        divider.layer?.backgroundColor = Palette.divider.cgColor
        container.addSubview(divider)

        results = ResultsView(frame: .zero)
        results.onActivate = { [weak self] idx in self?.activate(idx) }
        container.addSubview(results)
    }

    private func layout(rows: Int) {
        let listHeight = rows > 0 ? CGFloat(rows) * results.rowHeight + 10 : 0
        let totalHeight = headerHeight + listHeight
        let frame = NSRect(x: panel.frame.origin.x, y: topY - totalHeight, width: width, height: totalHeight)
        panel.setFrame(frame, display: true)
        field.frame = NSRect(x: 18, y: totalHeight - headerHeight + 12, width: width - 36, height: 30)
        divider.isHidden = rows == 0
        divider.frame = NSRect(x: 12, y: totalHeight - headerHeight, width: width - 24, height: 1)
        results.frame = NSRect(x: 0, y: 4, width: width, height: max(0, listHeight - 6))
        results.needsDisplay = true
    }

    private func ensureHistory() -> [Entry] {
        if let h = historyEntries { return h }
        let loaded = loadZshHistory()
        historyEntries = loaded
        return loaded
    }

    private func fillSelectedHistory() {
        guard results.selected >= 0 && results.selected < results.items.count else { return }
        let item = results.items[results.selected]
        guard item.kind == .history else { return }
        field.stringValue = "!" + item.path
        if let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: field.stringValue.utf16.count, length: 0)
        }
        updateResults(field.stringValue)
    }

    private func updateResults(_ raw: String) {
        if raw.hasPrefix("!") {
            let cmd = String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)
            let history = ensureHistory()
            var list: [Entry] = []

            if cmd.isEmpty {
                list = Array(history.prefix(maxRows))
                if list.isEmpty {
                    list = [Entry(name: "Type a shell command to run…", lower: "", path: "", subtitle: "zsh -lc", kind: .shell)]
                }
            } else {
                list.append(Entry(name: cmd, lower: cmd.lowercased(), path: cmd, subtitle: "run", kind: .shell))
                let q = cmd.lowercased()
                var scored: [(Entry, Int, Int)] = []
                scored.reserveCapacity(64)
                for (recencyIdx, h) in history.enumerated() {
                    if h.path == cmd { continue }
                    guard let s = fuzzyScore(query: q, target: h.lower) else { continue }
                    // Mild recency tie-breaker (history is already most-recent first)
                    scored.append((h, s, -recencyIdx))
                }
                scored.sort { a, b in
                    if a.1 != b.1 { return a.1 > b.1 }
                    return a.2 > b.2
                }
                list.append(contentsOf: scored.prefix(maxRows - 1).map { $0.0 })
            }

            results.items = list
            results.selected = 0
            layout(rows: list.count)
            return
        }

        let query = raw.trimmingCharacters(in: .whitespaces).lowercased()
        let filtered: [Entry]
        if query.isEmpty {
            filtered = Array(allEntries.sorted { a, b in
                let fa = freq[a.path, default: 0]
                let fb = freq[b.path, default: 0]
                if fa != fb { return fa > fb }
                if a.kind.rawValue != b.kind.rawValue { return a.kind.rawValue < b.kind.rawValue }
                return a.lower < b.lower
            }.prefix(maxRows))
        } else {
            var scored: [(Entry, Int)] = []
            scored.reserveCapacity(32)
            for e in allEntries {
                guard let base = fuzzyScore(query: query, target: e.lower) else { continue }
                let boost = min(freq[e.path, default: 0] * 150, 1500) + (e.kind == .app ? 200 : 0)
                scored.append((e, base + boost))
            }
            scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.lower < $1.0.lower }
            filtered = Array(scored.prefix(maxRows).map { $0.0 })
        }

        results.items = filtered
        results.selected = 0
        layout(rows: filtered.count)
    }

    private func moveSelection(_ delta: Int) {
        guard !results.items.isEmpty else { return }
        let count = results.items.count
        results.selected = (results.selected + delta + count) % count
        results.needsDisplay = true
    }

    private func activate(_ index: Int? = nil) {
        let idx = index ?? results.selected
        guard idx >= 0 && idx < results.items.count else { return }
        execute(results.items[idx])
    }

    func controlTextDidChange(_ obj: Notification) {
        updateResults(field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)):
            NSApp.terminate(nil)
            return true
        case #selector(NSResponder.insertNewline(_:)):
            activate()
            return true
        case #selector(NSResponder.moveDown(_:)):
            moveSelection(1)
            return true
        case #selector(NSResponder.moveUp(_:)),
             #selector(NSResponder.insertBacktab(_:)):
            moveSelection(-1)
            return true
        case #selector(NSResponder.insertTab(_:)):
            if field.stringValue.hasPrefix("!"),
               results.selected >= 0 && results.selected < results.items.count,
               results.items[results.selected].kind == .history {
                fillSelectedHistory()
            } else {
                moveSelection(1)
            }
            return true
        default:
            return false
        }
    }
}

#if !LAUNCHER_TESTS
if toggleExistingInstanceIfRunning() {
    exit(0)
}

let app = NSApplication.shared
let delegate = LauncherApp()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
#endif
