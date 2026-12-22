import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum Delivery: String, CaseIterable, Identifiable {
    case cursor, clipboard, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cursor: return "自动输入"
        case .clipboard: return "仅复制"
        case .history: return "仅存列表"
        }
    }
    var icon: String {
        switch self {
        case .cursor: return "text.cursor"
        case .clipboard: return "doc.on.clipboard"
        case .history: return "list.bullet"
        }
    }

    static func load(_ defaults: UserDefaults) -> Delivery {
        if let value = defaults.string(forKey: "delivery"), let stored = Delivery(rawValue: value) {
            return stored
        }
        // Respect the old explicit opt-out. Otherwise retain clipboard behavior until access is granted.
        return defaults.object(forKey: "autoCopy") as? Bool == false ? .history : .cursor
    }
}

// Hold only opaque references and numeric cursor metadata for the current take.
// We never read the text, window title, URL or contents of the general pasteboard.
struct InputField {
    let pid: pid_t
    let appName: String
    let window: AXUIElement
    let element: AXUIElement
    let offset: Int?
    let count: Int?

    func sameField(as other: InputField) -> Bool {
        pid == other.pid && CFEqual(window, other.window) && CFEqual(element, other.element)
    }
    func unchanged(from previous: InputField) -> Bool {
        sameField(as: previous) && offset == previous.offset && count == previous.count
    }
    func advanced(from previous: InputField) -> Bool {
        guard sameField(as: previous) else { return false }
        if let old = previous.offset, let current = offset, current > old { return true }
        if let old = previous.count, let current = count, current > old { return true }
        return false
    }
}

enum InputTarget {
    case field(InputField)
    case unavailable(String)
    var appName: String? {
        if case .field(let field) = self { return field.appName }
        return nil
    }
}

enum PasteResult {
    case posted(InputField)
    case skipped(String)
}

// Injected in tests so no event ever leaves a test process.
struct CursorInput {
    var authorized: () -> Bool
    var focused: () -> InputTarget
    var post: (pid_t) -> Bool

    static let permissionHint = "请为声笺开启辅助功能"
    static let system = CursorInput(
        authorized: { AXIsProcessTrusted() && CGPreflightPostEventAccess() },
        focused: currentField, post: sendPaste)

    func capture() -> InputTarget {
        guard authorized() else { return .unavailable(Self.permissionHint) }
        return focused()
    }

    func paste(into target: InputTarget, clipboardUnchanged: () -> Bool) -> PasteResult {
        switch target {
        case .unavailable(let reason): return .skipped(reason)
        case .field(let initial):
            guard authorized() else { return .skipped(Self.permissionHint) }
            guard case .field(let current) = focused(), current.unchanged(from: initial) else {
                return .skipped("输入位置已变化")
            }
            guard clipboardUnchanged() else { return .skipped("剪贴板已有新内容") }
            guard post(initial.pid) else { return .skipped("未能自动输入") }
            return .posted(initial)
        }
    }

    func didInsert(into initial: InputField) -> Bool {
        guard case .field(let current) = capture() else { return false }
        return current.advanced(from: initial)
    }

    static func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if AXIsProcessTrustedWithOptions(options) && !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func reference(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let result = attribute(element, key), CFGetTypeID(result) == AXUIElementGetTypeID() else {
            return nil
        }
        let child = result as! AXUIElement
        AXUIElementSetMessagingTimeout(child, 0.18)
        return child
    }

    private static func selection(_ element: AXUIElement) -> CFRange? {
        guard let value = attribute(element, kAXSelectedTextRangeAttribute),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0
        else { return nil }
        return range
    }

    static func allows(bundle: String) -> Bool {
        // A multiline paste in a shell can execute a command. Leave shell input manual.
        ![
            "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
            "dev.warp.Warp-Stable", "io.alacritty", "net.kovidgoyal.kitty", "org.wezfurlong.wezterm",
            "com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.Passwords",
        ].contains(bundle)
    }

    static func editable(
        role: String, subrole: String?, enabled: Bool?, editable: Bool?,
        protected: Bool, selectionLength: Int?
    ) -> Bool {
        guard !protected, subrole != kAXSecureTextFieldSubrole, enabled != false, editable != false,
            (selectionLength ?? 0) == 0
        else { return false }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) { return true }
        return editable == true && selectionLength != nil && ["AXGroup", "AXWebArea"].contains(role)
    }

    private static func currentField() -> InputTarget {
        let noField = InputTarget.unavailable("请先点入输入框")
        guard let front = NSWorkspace.shared.frontmostApplication, front.isActive, !front.isTerminated,
            front.processIdentifier != getpid()
        else { return noField }
        let pid = front.processIdentifier
        let bundle = front.bundleIdentifier ?? ""
        guard allows(bundle: bundle), !IsSecureEventInputEnabled() else {
            return .unavailable("安全输入或终端仅支持手动粘贴")
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.18)
        // Electron may lazily expose the editor's accessibility tree (including ChatGPT for Mac).
        if bundle == "com.openai.codex"
            || (front.bundleURL.map {
                FileManager.default.fileExists(
                    atPath: $0.appendingPathComponent(
                        "Contents/Frameworks/Electron Framework.framework"
                    ).path)
            } ?? false)
        {
            if attribute(app, "AXManualAccessibility") as? Bool != true {
                AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            }
        }
        guard let window = reference(app, kAXFocusedWindowAttribute),
            let field = reference(app, kAXFocusedUIElementAttribute),
            let role = attribute(field, kAXRoleAttribute) as? String
        else { return noField }
        let subrole = attribute(field, kAXSubroleAttribute) as? String
        let range = selection(field)
        guard
            editable(
                role: role, subrole: subrole,
                enabled: attribute(field, kAXEnabledAttribute) as? Bool,
                editable: attribute(field, "AXEditable") as? Bool,
                protected: attribute(field, "AXProtectedContent") as? Bool == true,
                selectionLength: range?.length)
        else {
            if subrole == kAXSecureTextFieldSubrole { return .unavailable("密码框不自动输入") }
            if let range, range.length > 0 { return .unavailable("已保留选中的文字") }
            return noField
        }
        let count = attribute(field, kAXNumberOfCharactersAttribute) as? Int
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return noField }
        return .field(
            InputField(
                pid: pid, appName: front.localizedName ?? "当前应用", window: window,
                element: field, offset: range?.location, count: count))
    }

    private static func sendPaste(_ pid: pid_t) -> Bool {
        let held = CGEventSource.flagsState(.combinedSessionState)
        guard held.intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]).isEmpty,
            !IsSecureEventInputEnabled(),
            let source = CGEventSource(stateID: .privateState),
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false),
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { return false }
        // One targeted paste. Never post Return, activate a window or retry an ambiguous delivery.
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
