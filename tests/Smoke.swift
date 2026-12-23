import AppKit
import ApplicationServices
// Native integration tests. Never read or replace the user's general pasteboard.
import Foundation
import SwiftUI

// Real CF object identity, fake focus and paste. These handles never receive any AX message.
private final class FakeEditor {
    var allowed = true
    var pid: pid_t = 4242
    var window = AXUIElementCreateApplication(4243)
    var field = AXUIElementCreateApplication(4244)
    var offset = 0
    var count = 0
    var posts = 0
    var accepts = true
    var unavailable: String?
    var duringLookup: (() -> Void)?
    var client: CursorInput {
        CursorInput(
            authorized: { self.allowed },
            focused: {
                self.duringLookup?()
                if let reason = self.unavailable { return .unavailable(reason) }
                return .field(
                    InputField(
                        pid: self.pid, appName: "文本编辑", window: self.window, element: self.field,
                        offset: self.offset, count: self.count))
            },
            post: { pid in
                guard self.pid == pid else { return false }
                self.posts += 1
                if self.accepts {
                    self.offset += 1
                    self.count += 1
                }
                return true
            })
    }
}

@main
struct Smoke {
    static func check(_ condition: @autoclosure () -> Bool, _ label: String) {
        guard condition() else {
            FileHandle.standardError.write(Data(("FAILED " + label + "\n").utf8))
            exit(1)
        }
        print("ok", label)
    }

    @discardableResult static func wait(_ seconds: TimeInterval, _ test: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(seconds)
        while !test(), Date() < limit { RunLoop.current.run(until: Date().addingTimeInterval(0.025)) }
        return test()
    }
    static func pause(_ s: TimeInterval) { wait(s) { false } }

    @MainActor
    static func snapshot(_ d: Desk, _ name: String) {
        let view = NSHostingView(rootView: MainView(d: d))
        let rect = NSMakeRect(0, 0, 914, 674)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        view.setFrameSize(rect.size)
        window.display()
        view.layoutSubtreeIfNeeded()
        pause(0.18)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(2) }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let url = URL(fileURLWithPath: ".localwork/" + name + ".png")
        try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
        window.orderOut(nil)
    }

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let args = CommandLine.arguments
        let privateName = NSPasteboard.Name("com.yukee.shengjian.test." + UUID().uuidString)
        let pb = NSPasteboard(name: privateName)
        let suite = "com.yukee.shengjian.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        var secrets = [Engine: String]()
        let editor = FakeEditor()
        defaults.set(false, forKey: "autoCopy")
        check(Delivery.load(defaults) == .history, "migrate opt-out without touching clipboard")
        defaults.removeObject(forKey: "autoCopy")
        check(Delivery.load(defaults) == .cursor, "new and old copy users default to cursor")
        let d = Desk(
            defaults: defaults, board: pb, cursor: editor.client, readSecret: { secrets[$0] ?? "" },
            writeSecret: { provider, key in secrets[provider] = key })
        defer {
            pb.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            d.shutdown()
        }
        d.handle(["type": "connection", "connected": true])
        check(!d.touchReady && d.triggerHint == "按住 BOOT", "older BOOT firmware")
        d.handle(["type": "connection", "connected": true, "touch": "blocked"])
        check(d.touchBlocked && !d.touchReady, "touch unavailable after power-on lockout")
        d.handle(["type": "connection", "connected": true, "touch": "ready"])
        check(!d.touchBlocked && d.triggerHint.contains("白圈"), "touch and BOOT ready")
        d.hotkeyOK = true
        d.floatStatus = false
        check(d.style == .raw && d.selected == .ark && d.autoCopy && !d.ready, "cloud defaults and key required")
        if args.contains("--render") {
            d.page = .speech
            editor.allowed = false
            d.refreshInputPermission()
            snapshot(d, "setup")
            editor.allowed = true
            d.refreshInputPermission()
            d.page = .desk
        }
        d.toggle()
        check(!d.waiting && d.page == .speech, "unconfigured key opens settings")
        check(!d.saveKey(.ark, "  ") && !d.saveKey(.ark, "key with spaces"), "reject malformed secrets")
        check(d.saveKey(.ark, "fixture-only") && d.ready && !d.hasSpeech, "single Ark key works")
        check(d.saveKey(.speech, "simulated-speech") && d.selected == .ark, "separate speech service")
        check(
            !String(describing: defaults.persistentDomain(forName: suite)).contains("fixture-only"),
            "no credential in preferences")
        d.selected = .speech
        d.saveKey(.speech, "", remove: true)
        check(!d.ready && d.hasArk && !d.hasSpeech && d.selected == .speech, "no silent provider fallback")
        d.selected = .ark
        d.keyStatus = ""
        d.page = .desk
        if args.contains("--render") { snapshot(d, "idle") }
        d.handle(["type": "begin", "id": 900])
        d.handle(["type": "partial", "text": "临时文字", "id": 900])
        check(pb.string(forType: .string) == nil && editor.posts == 0, "partials never copied or pasted")
        d.handle(["type": "raw", "id": 900, "text": "明天下午3点开会，记得带上 ESP32 开发板。", "ms": 4250, "source": "豆包大模型"])
        check(pb.string(forType: .string) == d.items.first?.raw, "raw copied")
        check(wait(1) { d.status.hasPrefix("已输入到") } && editor.posts == 1, "one paste confirmed by cursor")
        if args.contains("--render") { snapshot(d, "inserted") }
        d.handle(["type": "raw", "id": 900, "text": "重复定稿"])
        check(editor.posts == 1, "no duplicate insertion")
        d.handle(["type": "begin", "id": 901])
        pb.clearContents()
        pb.setString("中途复制", forType: .string)
        d.handle(["type": "raw", "id": 901, "text": "你好，今天下午3点开会，请帮我整理会议记录。", "ms": 5350, "source": "豆包大模型"])
        check(
            pb.string(forType: .string) == "中途复制" && d.items.count == 2 && editor.posts == 1,
            "respect later clipboard change")
        d.handle(["type": "begin", "id": 902])
        d.cancel()
        d.handle(["type": "raw", "id": 902, "text": "迟到的听写"])
        check(
            pb.string(forType: .string) == "中途复制" && d.items.count == 2 && editor.posts == 1,
            "no late copy after cancel")
        d.handle(["type": "begin", "id": 903, "ticket": "expired"])
        check(!d.recording, "late host start discarded")
        d.handle(["type": "begin", "id": 904])
        d.handle(["type": "decoding", "id": 904])
        d.handle(["type": "begin", "id": 905, "button": true])
        d.handle(["type": "raw", "id": 904, "text": "前一段不会丢。"])
        check(d.items.first?.text == "前一段不会丢。" && !d.recording, "busy board cannot replace previous take")
        d.items.removeFirst()
        d.copy(d.activeText)
        if args.contains("--render") {
            for (page, name) in [
                (Page.desk, "result"), (.clips, "clips"), (.writing, "writing"), (.speech, "speech"),
            ] {
                d.page = page
                snapshot(d, name)
            }
            d.page = .desk
            editor.allowed = false
            d.refreshInputPermission()
            snapshot(d, "enable")
            editor.allowed = true
            d.refreshInputPermission()
        }
        let before = editor.posts
        func simulate(_ change: () -> Void) {
            d.handle(["type": "begin", "button": true, "id": 906])
            d.handle(["type": "decoding", "id": 906])
            change()
            d.handle(["type": "raw", "id": 906, "text": "应当只复制"])
        }
        simulate { editor.pid += 1 }
        check(editor.posts == before && d.status.contains("位置已变化"), "changed process refused")
        simulate { editor.window = AXUIElementCreateApplication(4246) }
        check(editor.posts == before && d.status.contains("位置已变化"), "changed window refused")
        simulate { editor.field = AXUIElementCreateApplication(4247) }
        check(editor.posts == before && d.status.contains("位置已变化"), "changed editor refused")
        simulate { editor.offset += 1 }
        check(editor.posts == before && d.status.contains("位置已变化"), "moved caret refused")
        simulate { editor.count += 1 }
        check(editor.posts == before && d.status.contains("位置已变化"), "changed draft length refused")
        simulate {
            d.focusChanged(to: 7000)
            d.focusChanged(to: editor.pid)
        }
        check(editor.posts == before && d.status.contains("位置已变化"), "switching back does not re-arm paste")
        simulate { d.focusChanged(to: nil) }
        check(editor.posts == before, "screen lock or changed Space disarms paste")
        simulate { editor.allowed = false }
        check(editor.posts == before && d.status.contains("辅助功能"), "permission revoked")
        simulate { editor.allowed = true }
        check(
            editor.posts == before && d.status.contains("辅助功能"),
            "permission granted mid-take does not redirect text")
        editor.unavailable = "密码框不自动输入"
        simulate { editor.unavailable = nil }
        check(
            editor.posts == before && pb.string(forType: .string) == "应当只复制", "no initial target stays copy only")
        simulate {
            editor.duringLookup = {
                pb.clearContents()
                pb.setString("最后一次复制", forType: .string)
            }
        }
        editor.duringLookup = nil
        check(
            editor.posts == before && pb.string(forType: .string) == "最后一次复制", "clipboard race during focus check")
        d.delivery = .history
        simulate {}
        check(
            editor.posts == before && pb.string(forType: .string) == "最后一次复制"
                && Delivery.load(defaults) == .history,
            "history-only preference is persistent")
        d.delivery = .clipboard
        simulate {}
        check(editor.posts == before && pb.string(forType: .string) == "应当只复制", "copy-only bypasses insertion")
        d.delivery = .cursor
        editor.accepts = false
        simulate {}
        pause(0.45)
        check(editor.posts == before + 1 && d.status.contains("若输入框未显示"), "unconfirmed paste never retried")
        editor.accepts = true
        check(
            !CursorInput.allows(bundle: "com.apple.Terminal") && CursorInput.allows(bundle: "com.openai.codex"),
            "terminal excluded, ChatGPT allowed")
        func eligible(
            _ role: String, _ subrole: String? = nil, _ secure: Bool = false, _ selected: Int = 0,
            _ editable: Bool? = nil
        ) -> Bool {
            CursorInput.editable(
                role: role, subrole: subrole, enabled: true, editable: editable, protected: secure,
                selectionLength: selected)
        }
        check(
            !eligible("AXTextField", "AXSecureTextField") && !eligible("AXTextArea", nil, true)
                && !eligible("AXTextArea", nil, false, 3) && !eligible("AXButton")
                && !eligible("AXTextField", nil, false, 0, false) && !eligible("AXWebArea")
                && eligible("AXTextArea") && eligible("AXTextField") && eligible("AXGroup", nil, false, 0, true),
            "editable focus guard, secure and selected text protection")
        d.delivery = .clipboard
        for id in 910..<944 {
            d.handle(["type": "begin", "id": id])
            d.handle(["type": "raw", "id": id, "text": "听写 \(id)"])
        }
        check(d.items.count == 30 && d.items.first?.text == "听写 943", "bounded history")
        d.clear()
        check(d.items.isEmpty && pb.string(forType: .string) == "听写 943", "clear speech shelf only")
        do {
            d.connected = false
            d.start(binding: args.contains("--hardware") ? nil : "NO-USB-FOR-SIMULATION")
            check(d.hasArk && d.ready, "key reloaded from injected store")
            d.hotwords = "不应随测试音频发送的内容"
            let sample = try! Data(contentsOf: URL(fileURLWithPath: ".localwork/check.pcm"))
            d.checkConnection(.ark, sample: sample)
            check(
                wait(8) { !d.busy } && d.modelID == "doubao-seed-2-1-lite-260915" && d.checkNote.contains("开会"),
                "only a verified speech model replaces an unavailable one")
            check(
                pb.string(forType: .string) == "听写 943" && d.items.isEmpty,
                "probe leaves clipboard and history untouched")
            d.hotwords = ""
            d.delivery = .cursor
            let pasteCount = editor.posts
            d.model = Desk.defaultModel
            d.style = .light
            d.handle(["type": "begin", "id": 1000])
            d.handle(["type": "decoding", "id": 1000])
            d.handle(["type": "raw", "id": 1000, "source": "豆包大模型", "text": "嗯，今天下午三点开会，明天给小李发会议记录", "ms": 6200])
            check(
                wait(3) { !d.busy } && pb.string(forType: .string) == "今天下午三点开会，明天给小李发会议记录。",
                "light cleanup and copy")
            check(editor.posts == pasteCount + 1, "cleaned output pasted once")
            d.instruction = templates[1].1
            d.style = .prompt
            d.reformatLatest()
            let expected = "- 今天下午三点开会\n- 明天给小李发会议记录"
            check(
                wait(6) { !d.busy } && d.items.first?.style == .prompt && d.activeText == expected
                    && d.activeText == pb.string(forType: .string), "mock Ark prompt and copy")
            check(d.items.first?.raw.hasPrefix("嗯，") == true, "original preserved")
            check(editor.posts == pasteCount + 1, "manual reformat never triggers paste")
            d.handle(["type": "begin", "id": 1004, "button": true])
            d.handle(["type": "decoding", "id": 1004])
            d.handle(["type": "raw", "id": 1004, "text": "嗯，今天下午三点开会，明天给小李发会议记录"])
            check(
                editor.posts == pasteCount + 1 && wait(5) { !d.busy } && editor.posts == pasteCount + 2
                    && pb.string(forType: .string) == expected, "only the finished Prompt draft goes to the cursor"
            )
            d.showOriginal = true
            check(d.activeText.hasPrefix("嗯，"), "switch to original")
            d.showOriginal = false
            let previous = d.items.first!.text
            pb.clearContents()
            pb.setString("protected", forType: .string)
            d.instruction = ""
            d.reformatLatest()
            check(
                wait(2) { !d.busy } && d.items.first?.text == previous
                    && pb.string(forType: .string) == "protected", "failed rewrite preserves draft")
            d.instruction = templates[0].1
            d.handle(["type": "begin", "id": 1001])
            d.handle(["type": "decoding", "id": 1001])
            d.handle(["type": "raw", "id": 1001, "text": "模拟拒绝"])
            check(
                wait(6) { !d.busy } && d.items.first?.raw == "模拟拒绝" && pb.string(forType: .string) == "protected"
                    && !d.status.contains("do-not-echo") && d.status.contains("Key"),
                "401 retains original without copying or leaking response")
            let count = d.items.count
            d.handle(["type": "begin", "id": 1002])
            d.handle(["type": "decoding", "id": 1002])
            d.handle(["type": "raw", "id": 1002, "text": "取消这段话"])
            pause(0.18)
            d.cancel()
            pause(0.65)
            check(
                d.items.count == count && pb.string(forType: .string) == "protected"
                    && editor.posts == pasteCount + 2,
                "cancel before late HTTP response")
            d.style = .raw
            d.clear()
        }
        if args.contains("--hardware") {
            let ok = wait(5) { d.connected }
            check(ok, "USB beacon · " + d.boardMessage)
            pb.clearContents()
            pb.setString("before", forType: .string)
            d.toggle()
            check(wait(2) { d.recording }, "USB capture begins")
            pause(0.28)
            d.cancel()
            pause(0.5)
            check(!d.recording && pb.string(forType: .string) == "before", "cancel leaves pasteboard alone")
            d.toggle()
            check(wait(2) { d.recording }, "second take begins")
            pause(0.38)
            let play = Process()
            play.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            play.arguments = [".localwork/loud.wav"]
            try! play.run()
            check(wait(10) { !play.isRunning }, "play known speech locally")
            pause(0.4)
            d.toggle()
            check(wait(8) { !d.recording && !d.busy }, "USB capture ends")
            let raw = d.items.first?.raw ?? ""
            check(
                raw == "你好，今天下午3点开会，请帮我整理会议记录。" && pb.string(forType: .string) == raw
                    && d.items.first?.source == "豆包大模型",
                "physical microphone to WAV to simulated Ark to isolated pasteboard")
        }
    }
}
