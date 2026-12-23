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

// Electron can defer exposing web content for two seconds. Repeating the
// request on every focus check can restart that delay. No field is cached.
struct EditorPreparation {
    static let chat = "com.openai.codex"
    private var last: (pid: pid_t, time: TimeInterval)?

    mutating func prepare(pid: pid_t, now: TimeInterval, enable: () -> Bool) {
        if let last, last.pid == pid, now - last.time < 4 { return }
        if enable() { last = (pid, now) }
    }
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

    fileprivate static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        if let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
            AXUIElementSetMessagingTimeout(value as! AXUIElement, 0.18)
        }
        return value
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

    // Called only on the main run loop. Prepare the Electron bridge, never a
    // prospective paste target. The user must still focus a field before begin.
    private static var preparation = EditorPreparation()
    private static func enableElectron(_ app: AXUIElement) -> Bool {
        if attribute(app, "AXManualAccessibility") as? Bool == true { return true }
        return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }

    static func prepareChat(_ front: NSRunningApplication) {
        guard front.bundleIdentifier == EditorPreparation.chat,
            !front.isTerminated, front.isActive, !IsSecureEventInputEnabled(), system.authorized()
        else { return }
        let pid = front.processIdentifier
        preparation.prepare(pid: pid, now: ProcessInfo.processInfo.systemUptime) {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.18)
            return enableElectron(app)
        }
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
        let chat = bundle == EditorPreparation.chat
        if chat {
            prepareChat(front)
        } else if front.bundleURL.map({
            FileManager.default.fileExists(
                atPath: $0.appendingPathComponent(
                    "Contents/Frameworks/Electron Framework.framework"
                ).path)
        }) == true {
            _ = enableElectron(app)
        }
        let result = EditorFocus.system.resolve(
            app: app, pid: pid, name: front.localizedName ?? "当前应用", chat: chat)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
            !IsSecureEventInputEnabled()
        else { return noField }
        return result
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

// Use only the focused element and its immediate editing context. In
// particular, never search a window for a likely-looking text box.
struct EditorFocus {
    let read: (AXUIElement, String) -> CFTypeRef?
    let owner: (AXUIElement) -> pid_t?
    let canSetRange: (AXUIElement) -> Bool
    let systemWide: () -> AXUIElement

    static let system = EditorFocus(
        read: CursorInput.attribute,
        owner: { element in
            var pid: pid_t = 0
            return AXUIElementGetPid(element, &pid) == .success ? pid : nil
        },
        canSetRange: { element in
            // A capability check, never a read or write of the text value.
            var writable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &writable)
                == .success && writable.boolValue
        },
        systemWide: {
            let root = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(root, 0.18)
            return root
        })

    private func reference(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(element, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func selection(_ element: AXUIElement) -> CFRange? {
        guard let value = read(element, kAXSelectedTextRangeAttribute),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0
        else { return nil }
        return range
    }

    func resolve(app: AXUIElement, pid: pid_t, name: String, chat: Bool) -> InputTarget {
        let window = reference(app, kAXFocusedWindowAttribute)
        let field = reference(app, kAXFocusedUIElementAttribute)
        let noField = InputTarget.unavailable("请先点入输入框")
        if !chat && window == nil { return noField }

        // nil means missing or container-only focus. An explicit refusal is
        // final, even if a different AX route would have found an editor.
        func inspect(_ node: AXUIElement, alternative: Bool) -> InputTarget? {
            if chat && owner(node) != pid { return .unavailable("输入位置已变化") }
            let subrole = read(node, kAXSubroleAttribute) as? String
            if subrole == kAXSecureTextFieldSubrole || read(node, "AXProtectedContent") as? Bool == true {
                return .unavailable("密码框不自动输入")
            }
            let range = selection(node)
            if let range, range.length > 0 { return .unavailable("已保留选中的文字") }
            let enabled = read(node, kAXEnabledAttribute) as? Bool
            var editable = read(node, "AXEditable") as? Bool
            guard enabled != false, editable != false else {
                return chat ? .unavailable("ChatGPT 当前控件不可编辑") : noField
            }
            guard let role = read(node, kAXRoleAttribute) as? String else { return nil }
            let container = ["AXGroup", "AXWebArea"].contains(role)
            if chat && role == "AXGroup" && editable == nil && range != nil
                && read(node, kAXFocusedAttribute) as? Bool == true && canSetRange(node)
            {
                editable = true
            }
            guard
                CursorInput.editable(
                    role: role, subrole: subrole, enabled: enabled, editable: editable,
                    protected: false, selectionLength: range?.length)
            else {
                if container
                    || ["AXWindow", "AXScrollArea", "AXStaticText", "AXApplication", "AXParagraph"].contains(role)
                {
                    return nil
                }
                return noField
            }
            let fieldWindow = chat ? reference(node, kAXWindowAttribute) : nil
            if let fieldWindow, let window, !CFEqual(fieldWindow, window) {
                return .unavailable("输入位置已变化")
            }
            guard let confirmed = window ?? fieldWindow, !chat || owner(confirmed) == pid else {
                return .unavailable("未确认编辑窗口")
            }
            if alternative || window == nil {
                guard fieldWindow != nil, range != nil, read(node, kAXFocusedAttribute) as? Bool == true
                else { return .unavailable("未确认编辑光标") }
            }
            return .field(
                InputField(
                    pid: pid, appName: name, window: confirmed, element: node,
                    offset: range?.location, count: read(node, kAXNumberOfCharactersAttribute) as? Int))
        }

        if let field, let result = inspect(field, alternative: false) { return result }
        guard chat else { return noField }
        let global = reference(systemWide(), kAXFocusedUIElementAttribute)
        if let global, field.map({ CFEqual(global, $0) }) != true,
            let result = inspect(global, alternative: true)
        {
            return result
        }
        guard var leaf = global ?? field else { return .unavailable("ChatGPT 暂未报告焦点") }
        // A text run in an editable paragraph can have focus instead of the
        // editor itself. Do not walk through the page or into its siblings.
        for _ in 0..<2 {
            guard let role = read(leaf, kAXRoleAttribute) as? String,
                ["AXStaticText", "AXParagraph", "AXGroup"].contains(role),
                let parent = reference(leaf, kAXParentAttribute), !CFEqual(leaf, parent)
            else { break }
            if let result = inspect(parent, alternative: true) { return result }
            leaf = parent
        }
        return .unavailable("ChatGPT 暂未识别到编辑框")
    }
}
