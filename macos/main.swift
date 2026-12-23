import AppKit
import Carbon.HIToolbox
import SwiftUI

private let keySignature: OSType = 0x534a_4d43
private func onHotKey(_ handler: EventHandlerCallRef?, _ event: EventRef?, _ ctx: UnsafeMutableRawPointer?)
    -> OSStatus
{
    guard let event, let ctx else { return OSStatus(eventNotHandledErr) }
    var key = EventHotKeyID()
    let code = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
        nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
    guard code == noErr, key.signature == keySignature else { return OSStatus(eventNotHandledErr) }
    let delegate = Unmanaged<Controller>.fromOpaque(ctx).takeUnretainedValue()
    if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
        delegate.down = false
    } else if !delegate.down {
        delegate.down = true
        delegate.desk.toggle()
    }
    return noErr
}

final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let desk = Desk()
    var down = false
    private var window: NSWindow!
    private var status: NSStatusItem!
    private var hot: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var toast: NSPanel?
    private var dismiss: DispatchWorkItem?
    private var accessTimer: Timer?
    private var iconName = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let bundle = Bundle.main.bundleIdentifier,
            let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
                .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier })
        {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        installMenu()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let tray = NSMenu()
        tray.delegate = self
        status.menu = tray
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 914, height: 674),
            styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
            defer: false)
        window.title = "声笺"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: MainView(d: desk))
        window.minSize = NSSize(width: 830, height: 605)
        window.center()
        window.setFrameAutosaveName("ShengJian.main")
        desk.stateChanged = { [weak self] in self?.refresh() }
        desk.notify = { [weak self] text, sticky in self?.display(text, sticky: sticky) }
        registerShortcut()
        desk.start()
        let notifications = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            notifications.addObserver(self, selector: #selector(focusChanged(_:)), name: name, object: nil)
        }
        accessTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.desk.permissionRequested else { return }
            self.desk.refreshInputPermission()
            if self.desk.inputAllowed { self.prepareEditor(NSWorkspace.shared.frontmostApplication) }
        }
        if !desk.ready { desk.page = .speech }
        refresh()
        show()
    }

    func applicationDidBecomeActive(_ notification: Notification) { desk.refreshInputPermission() }

    @objc private func focusChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        desk.focusChanged(to: app?.processIdentifier)
        if notification.name == NSWorkspace.didActivateApplicationNotification {
            prepareEditor(app)
        }
    }

    private func prepareEditor(_ app: NSRunningApplication?) {
        guard desk.delivery == .cursor, let app, app.bundleIdentifier == EditorPreparation.chat else { return }
        // Let the activation finish. This never acquires a paste target.
        DispatchQueue.main.async { [weak self] in
            guard self?.desk.delivery == .cursor, NSWorkspace.shared.frontmostApplication == app else { return }
            CursorInput.prepareChat(app)
        }
    }

    private func registerShortcut() {
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        guard
            InstallEventHandler(
                GetApplicationEventTarget(), onHotKey, 2, &types, Unmanaged.passUnretained(self).toOpaque(),
                &handler) == noErr
        else { return }
        let id = EventHotKeyID(signature: keySignature, id: 1)
        desk.hotkeyOK =
            RegisterEventHotKey(
                UInt32(kVK_Space), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hot)
            == noErr
    }
    private func refresh() {
        let next =
            desk.recording
            ? "record.circle.fill" : (desk.busy ? "ellipsis.circle" : (desk.connected ? "waveform" : "mic.slash"))
        guard next != iconName else { return }
        iconName = next
        let icon = NSImage(systemSymbolName: next, accessibilityDescription: "声笺")
        icon?.isTemplate = true
        status.button?.image = icon
        status.button?.toolTip = desk.recording ? "声笺正在听写" : "声笺 · " + desk.boardMessage
    }
    private func display(_ text: String, sticky: Bool) {
        dismiss?.cancel()
        toast?.orderOut(nil)
        guard desk.floatStatus, !(NSApp.isActive && window.isKeyWindow && window.isVisible && desk.page == .desk),
            let screen = NSScreen.main
        else { return }
        let content = NSHostingView(
            rootView: HStack(spacing: 10) {
                Image(
                    systemName: desk.recording
                        ? "waveform" : (text.hasPrefix("已输入") ? "checkmark.circle.fill" : "doc.on.clipboard")
                ).foregroundStyle(Color.mint)
                Text(text).font(.system(size: 14, weight: .medium)).lineLimit(3).foregroundStyle(Color.white)
            }.padding(.horizontal, 19).padding(.vertical, 14).frame(maxWidth: 450)
                .background(
                    Color(red: 0.04, green: 0.17, blue: 0.16).opacity(0.96), in: RoundedRectangle(cornerRadius: 16)
                ))
        let fit = content.fittingSize
        let rect = NSRect(
            x: screen.visibleFrame.midX - fit.width / 2, y: screen.visibleFrame.minY + 76, width: fit.width,
            height: fit.height)
        let panel = NSPanel(
            contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.contentView = content
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.orderFrontRegardless()
        toast = panel
        if !sticky {
            let hide = DispatchWorkItem { [weak panel] in panel?.orderOut(nil) }
            dismiss = hide
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.3, execute: hide)
        }
    }
    private func installMenu() {
        let bar = NSMenu()
        let appMenu = NSMenu(title: "声笺")
        appMenu.addItem(withTitle: "语音设置…", action: #selector(settings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏声笺", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出声笺", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "编辑")
        for (title, key, selector) in [
            ("撤销", "z", "undo:"), ("重做", "Z", "redo:"), ("剪切", "x", "cut:"), ("复制", "c", "copy:"),
            ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
        ] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = edit
        let view = NSMenu(title: "窗口")
        view.addItem(withTitle: "打开声笺", action: #selector(show), keyEquivalent: "1").target = self
        view.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        view.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        bar.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = view
        NSApp.mainMenu = bar
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(
            withTitle: desk.connected ? "ESP32-S3  ·  " + desk.engine : desk.boardMessage, action: nil,
            keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(
            withTitle: !desk.ready ? "设置 API Key" : (desk.recording ? "完成听写" : "开始听写"),
            action: !desk.ready ? #selector(settings) : (desk.connected && !desk.busy ? #selector(toggle) : nil),
            keyEquivalent: ""
        ).target = self
        if desk.recording || desk.busy {
            menu.addItem(withTitle: "取消听写", action: #selector(cancel), keyEquivalent: "").target = self
        }
        if !desk.items.isEmpty {
            menu.addItem(withTitle: "复制上一条", action: #selector(copyLast), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "打开声笺", action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: "语音设置…", action: #selector(settings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "退出声笺", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    @objc private func show() {
        toast?.orderOut(nil)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func toggle() { desk.toggle() }
    @objc private func cancel() { desk.cancel() }
    @objc private func copyLast() { if let item = desk.items.first { desk.copy(item.text) } }
    @objc private func settings() {
        desk.page = .speech
        show()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        accessTimer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        desk.shutdown()
        if let hot { UnregisterEventHotKey(hot) }
        if let handler { RemoveEventHandler(handler) }
    }
}

let app = NSApplication.shared
let controller = Controller()
app.setActivationPolicy(.regular)
app.delegate = controller
app.run()
