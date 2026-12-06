import AppKit
import Combine
import SwiftTerm

/// App-wide preferences, persisted in UserDefaults and applied live to every tab.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // Appearance
    @Published var fontName: String { didSet { d.set(fontName, forKey: "fontName") } }
    @Published var fontSize: Double { didSet { d.set(fontSize, forKey: "fontSize") } }
    @Published var foreground: NSColor { didSet { d.set(foreground.hex, forKey: "foreground") } }
    @Published var background: NSColor { didSet { d.set(background.hex, forKey: "background") } }
    @Published var backgroundOpacity: Double { didSet { d.set(backgroundOpacity, forKey: "backgroundOpacity") } }
    @Published var cursorColor: NSColor { didSet { d.set(cursorColor.hex, forKey: "cursorColor") } }
    @Published var selectionColor: NSColor { didSet { d.set(selectionColor.hex, forKey: "selectionColor") } }
    @Published var cursorShape: CursorShape { didSet { d.set(cursorShape.rawValue, forKey: "cursorShape") } }
    @Published var cursorBlink: Bool { didSet { d.set(cursorBlink, forKey: "cursorBlink") } }
    @Published var showCLITitle: Bool { didSet { d.set(showCLITitle, forKey: "showCLITitle") } }

    // Terminal
    @Published var optionAsMeta: Bool { didSet { d.set(optionAsMeta, forKey: "optionAsMeta") } }
    @Published var mouseReporting: Bool { didSet { d.set(mouseReporting, forKey: "mouseReporting") } }
    @Published var scrollback: Int { didSet { d.set(scrollback, forKey: "scrollback") } }

    // Sessions
    @Published var useLastFolder: Bool { didSet { d.set(useLastFolder, forKey: "useLastFolder") } }
    @Published var defaultFolder: String { didSet { d.set(defaultFolder, forKey: "defaultFolder") } }
    @Published var extraArguments: String { didSet { d.set(extraArguments, forKey: "extraArguments") } }
    @Published var confirmClose: Bool { didSet { d.set(confirmClose, forKey: "confirmClose") } }
    @Published var closeTabOnExit: Bool { didSet { d.set(closeTabOnExit, forKey: "closeTabOnExit") } }
    @Published var notifyWhenNeeded: Bool { didSet { d.set(notifyWhenNeeded, forKey: "notifyWhenNeeded") } }
    @Published var reopenTabs: Bool { didSet { d.set(reopenTabs, forKey: "reopenTabs") } }
    @Published var useClaudeForRunOptions: Bool {
        didSet {
            d.set(useClaudeForRunOptions, forKey: "useClaudeForRunOptions")
            if useClaudeForRunOptions && !oldValue { DispatchQueue.main.async { AgentOptionsStore.shared.prefetchAll() } }
        }
    }

    enum CursorShape: String, CaseIterable, Identifiable {
        case block, underline, bar
        var id: String { rawValue }
        var title: String { rawValue.capitalized }
    }

    struct Theme: Identifiable {
        let name: String
        let foreground: String, background: String, cursor: String, selection: String
        var id: String { name }
    }

    static let themes: [Theme] = [
        Theme(name: "Claude Dark", foreground: "#E6E6E6", background: "#1C1C1F", cursor: "#D97857", selection: "#3A5A7A"),
        Theme(name: "Claude Light", foreground: "#1F1E1D", background: "#FAF9F5", cursor: "#C96442", selection: "#B4D5FE"),
        Theme(name: "Solarized Dark", foreground: "#839496", background: "#002B36", cursor: "#93A1A1", selection: "#073642"),
        Theme(name: "Solarized Light", foreground: "#657B83", background: "#FDF6E3", cursor: "#586E75", selection: "#EEE8D5"),
        Theme(name: "Midnight", foreground: "#C8D3F5", background: "#13182E", cursor: "#82AAFF", selection: "#2F334D"),
        Theme(name: "Terminal Basic", foreground: "#000000", background: "#FFFFFF", cursor: "#7F7F7F", selection: "#A5CDFF"),
    ]

    static let systemFontName = "System Monospaced"

    /// Built-in defaults. Also the fallback when a stored value is missing or the wrong type.
    private static let defaultValues: [String: Any] = [
        "fontName": BundledFonts.defaultFontName, "fontSize": 13.0,
        "foreground": "#C8D3F5", "background": "#13182E", "backgroundOpacity": 1.0,
        "cursorColor": "#82AAFF", "selectionColor": "#2F334D",
        "cursorShape": CursorShape.block.rawValue, "cursorBlink": false, "showCLITitle": true,
        "optionAsMeta": true, "mouseReporting": true, "scrollback": 10_000,
        "useLastFolder": true, "defaultFolder": FileManager.default.homeDirectoryForCurrentUser.path,
        "extraArguments": "", "confirmClose": true, "closeTabOnExit": true, "useClaudeForRunOptions": true,
        "notifyWhenNeeded": true, "reopenTabs": true,
    ]

    private init() {
        d.register(defaults: Self.defaultValues)
        // Read defensively: a value written by hand (`defaults write`) with the wrong type or an
        // out-of-range number falls back to the default instead of crashing or breaking a tab.
        let store = UserDefaults.standard
        func string(_ key: String) -> String {
            (store.object(forKey: key) as? String) ?? (Self.defaultValues[key] as? String) ?? ""
        }
        func number(_ key: String, in range: ClosedRange<Double>) -> Double {
            let fallback = Self.defaultValues[key] as? Double ?? range.lowerBound
            guard let n = store.object(forKey: key) as? NSNumber else { return fallback }
            let v = n.doubleValue
            return v.isFinite && range.contains(v) ? v : fallback
        }
        func flag(_ key: String) -> Bool {
            (store.object(forKey: key) as? NSNumber)?.boolValue ?? (Self.defaultValues[key] as? Bool) ?? false
        }
        func color(_ key: String) -> NSColor {
            NSColor(hex: string(key)) ?? NSColor(hex: Self.defaultValues[key] as? String ?? "") ?? .gray
        }

        fontName = string("fontName")
        fontSize = number("fontSize", in: 9...28)
        foreground = color("foreground")
        background = color("background")
        backgroundOpacity = number("backgroundOpacity", in: 0.3...1)
        cursorColor = color("cursorColor")
        selectionColor = color("selectionColor")
        cursorShape = CursorShape(rawValue: string("cursorShape")) ?? .block
        cursorBlink = flag("cursorBlink")
        showCLITitle = flag("showCLITitle")
        optionAsMeta = flag("optionAsMeta")
        mouseReporting = flag("mouseReporting")
        let lines = (store.object(forKey: "scrollback") as? NSNumber)?.intValue ?? 10_000
        scrollback = (100...1_000_000).contains(lines) ? lines : 10_000
        useLastFolder = flag("useLastFolder")
        defaultFolder = string("defaultFolder")
        extraArguments = string("extraArguments")
        confirmClose = flag("confirmClose")
        closeTabOnExit = flag("closeTabOnExit")
        notifyWhenNeeded = flag("notifyWhenNeeded")
        reopenTabs = flag("reopenTabs")
        useClaudeForRunOptions = flag("useClaudeForRunOptions")
    }

    func apply(theme: Theme) {
        foreground = NSColor(hex: theme.foreground) ?? foreground
        background = NSColor(hex: theme.background) ?? background
        cursorColor = NSColor(hex: theme.cursor) ?? cursorColor
        selectionColor = NSColor(hex: theme.selection) ?? selectionColor
    }

    func resetToDefaults() {
        for key in d.dictionaryRepresentation().keys where Self.keys.contains(key) {
            d.removeObject(forKey: key)
        }
        let fresh = AppSettings.makeFresh()
        fontName = fresh.fontName; fontSize = fresh.fontSize
        foreground = fresh.foreground; background = fresh.background
        backgroundOpacity = fresh.backgroundOpacity; cursorColor = fresh.cursorColor
        selectionColor = fresh.selectionColor; cursorShape = fresh.cursorShape
        cursorBlink = fresh.cursorBlink; showCLITitle = fresh.showCLITitle
        optionAsMeta = fresh.optionAsMeta; mouseReporting = fresh.mouseReporting
        scrollback = fresh.scrollback; useLastFolder = fresh.useLastFolder
        defaultFolder = fresh.defaultFolder; extraArguments = fresh.extraArguments
        confirmClose = fresh.confirmClose
        closeTabOnExit = fresh.closeTabOnExit
        notifyWhenNeeded = fresh.notifyWhenNeeded
        reopenTabs = fresh.reopenTabs
        useClaudeForRunOptions = fresh.useClaudeForRunOptions
    }

    private static let keys: Set<String> = [
        "fontName", "fontSize", "foreground", "background", "backgroundOpacity", "cursorColor",
        "selectionColor", "cursorShape", "cursorBlink", "showCLITitle", "optionAsMeta",
        "mouseReporting", "scrollback", "useLastFolder", "defaultFolder", "extraArguments", "confirmClose", "closeTabOnExit", "useClaudeForRunOptions",
        "notifyWhenNeeded", "reopenTabs",
    ]
    private static func makeFresh() -> AppSettings { AppSettings() }

    // MARK: Derived values

    var font: NSFont {
        let size = CGFloat(fontSize)
        if fontName != Self.systemFontName, let f = NSFont(name: fontName, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    var cursorStyle: CursorStyle {
        switch (cursorShape, cursorBlink) {
        case (.block, true): return .blinkBlock
        case (.block, false): return .steadyBlock
        case (.underline, true): return .blinkUnderline
        case (.underline, false): return .steadyUnderline
        case (.bar, true): return .blinkBar
        case (.bar, false): return .steadyBar
        }
    }

    var decscusr: Int {
        switch cursorStyle {
        case .blinkBlock: return 1
        case .steadyBlock: return 2
        case .blinkUnderline: return 3
        case .steadyUnderline: return 4
        case .blinkBar: return 5
        case .steadyBar: return 6
        }
    }

    /// Options for a new terminal view (scrollback is fixed when the view is created).
    var terminalOptions: TerminalOptions {
        TerminalOptions(cursorStyle: cursorStyle, scrollback: scrollback)
    }

    /// Folder a new tab's picker starts with.
    var startFolder: String {
        // Not checked here, so opening the picker never touches a protected folder.
        useLastFolder ? Prefs.lastDirectory : defaultFolder
    }

    static var monospacedFontNames: [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
        // Use each family's regular face so the list stays short.
        let regular = families.compactMap { fam -> String? in
            NSFontManager.shared.font(withFamily: fam, traits: [], weight: 5, size: 12)?.fontName
        }
        return [systemFontName] + regular.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Pushes the current settings into a terminal view and its window. The cursor style is
    /// sent only when `sendCursorStyle` is true (when it changed), so other setting changes
    /// don't override a cursor style the CLI chose for itself.
    func apply(to tv: LocalProcessTerminalView, window: NSWindow?, sendCursorStyle: Bool) {
        // Only what changed is set: each color change repaints the whole terminal, and a font
        // change resizes it, which makes Claude redraw its screen.
        let font = self.font
        if tv.font != font { tv.font = font }
        let fg = foreground.usingColorSpace(.sRGB) ?? foreground
        if tv.nativeForegroundColor != fg { tv.nativeForegroundColor = fg }
        let bg = (background.usingColorSpace(.sRGB) ?? background).withAlphaComponent(CGFloat(backgroundOpacity))
        if tv.nativeBackgroundColor != bg { tv.nativeBackgroundColor = bg }
        if tv.caretColor != cursorColor { tv.caretColor = cursorColor }
        if tv.selectedTextBackgroundColor != selectionColor { tv.selectedTextBackgroundColor = selectionColor }
        if tv.optionAsMetaKey != optionAsMeta { tv.optionAsMetaKey = optionAsMeta }
        if tv.allowMouseReporting != mouseReporting { tv.allowMouseReporting = mouseReporting }
        // DECSCUSR: set the cursor style the same way a program would.
        if sendCursorStyle { tv.feed(text: "\u{1b}[\(decscusr) q") }
        if let window {
            let translucent = backgroundOpacity < 0.999
            if window.isOpaque == translucent { window.isOpaque = !translucent }
            let windowColor = translucent ? NSColor.clear : (background.usingColorSpace(.sRGB) ?? background)
            if window.backgroundColor != windowColor { window.backgroundColor = windowColor }
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        let r = Int(round(c.redComponent * 255)), g = Int(round(c.greenComponent * 255)), b = Int(round(c.blueComponent * 255))
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
