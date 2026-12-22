import AppKit
// Native integration tests. Never read or replace the user's general pasteboard.
import Foundation
import SwiftUI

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
        let d = Desk(
            defaults: defaults, board: pb, readSecret: { secrets[$0] ?? "" },
            writeSecret: { provider, key in secrets[provider] = key })
        defer {
            pb.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            d.shutdown()
        }
        d.connected = true
        d.hotkeyOK = true
        d.floatStatus = false
        check(d.style == .raw && d.selected == .ark && d.autoCopy && !d.ready, "cloud defaults and key required")
        if args.contains("--render") {
            d.page = .speech
            snapshot(d, "setup")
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
        check(pb.string(forType: .string) == nil, "partials never copied")
        d.handle(["type": "raw", "id": 900, "text": "明天下午3点开会，记得带上 ESP32 开发板。", "ms": 4250, "source": "豆包大模型"])
        check(pb.string(forType: .string) == d.items.first?.raw, "raw copied")
        d.handle(["type": "begin", "id": 901])
        pb.clearContents()
        pb.setString("中途复制", forType: .string)
        d.handle(["type": "raw", "id": 901, "text": "你好，今天下午3点开会，请帮我整理会议记录。", "ms": 5350, "source": "豆包大模型"])
        check(pb.string(forType: .string) == "中途复制" && d.items.count == 2, "respect later clipboard change")
        d.handle(["type": "begin", "id": 902])
        d.cancel()
        d.handle(["type": "raw", "id": 902, "text": "迟到的听写"])
        check(pb.string(forType: .string) == "中途复制" && d.items.count == 2, "no late copy after cancel")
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
        }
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
            d.model = Desk.defaultModel
            d.style = .light
            d.handle(["type": "begin", "id": 1000])
            d.handle(["type": "decoding", "id": 1000])
            d.handle(["type": "raw", "id": 1000, "source": "豆包大模型", "text": "嗯，今天下午三点开会，明天给小李发会议记录", "ms": 6200])
            check(
                wait(3) { !d.busy } && pb.string(forType: .string) == "今天下午三点开会，明天给小李发会议记录。",
                "light cleanup and copy")
            d.instruction = templates[1].1
            d.style = .prompt
            d.reformatLatest()
            let expected = "- 今天下午三点开会\n- 明天给小李发会议记录"
            check(
                wait(6) { !d.busy } && d.items.first?.style == .prompt && d.activeText == expected
                    && d.activeText == pb.string(forType: .string), "mock Ark prompt and copy")
            check(d.items.first?.raw.hasPrefix("嗯，") == true, "original preserved")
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
                d.items.count == count && pb.string(forType: .string) == "protected",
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
