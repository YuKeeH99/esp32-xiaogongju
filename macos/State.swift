import AVFoundation
import AppKit
import Foundation
import Security
import SwiftUI

enum Page: String, CaseIterable {
    case desk = "听写台"
    case clips = "剪贴板"
    case writing = "文字风格"
    case speech = "语音设置"
    var icon: String {
        switch self {
        case .desk: return "waveform"
        case .clips: return "doc.on.clipboard"
        case .writing: return "wand.and.stars"
        case .speech: return "slider.horizontal.3"
        }
    }
}

enum Style: String, CaseIterable {
    case raw, light, prompt
    var title: String {
        switch self {
        case .raw: return "原文"
        case .light: return "轻整理"
        case .prompt: return "自定义 Prompt"
        }
    }
    var detail: String {
        switch self {
        case .raw: return "保留识别结果，包括原有措辞和标点。"
        case .light: return "去掉独立的嗯、呃等停顿词，整理重复逗号和句末标点。"
        case .prompt: return "把本条原文和 Prompt 发给豆包整理，保留原文供核对。"
        }
    }
}

let templates = [
    ("自然口吻", "保留我说话的口吻，去掉语气词和重复，修正标点。技术名词保留原样。"),
    ("待办清单", "整理成待办清单，每行一条，每条前面使用 - 符号。不要增加原话没有的事项。"),
    ("微信消息", "写成简短自然的微信消息，直接表达，去掉口头禅。"),
    ("开发需求", "整理成简短、明确、便于 AI 执行的任务说明，保留所有原始限制和专有名词。"),
]

struct Clip: Identifiable {
    let id: UUID
    let created: Date
    let raw: String
    var text: String
    var style: Style
    let source: String
    let ms: Int
    let warning: String
    var length: String { String(format: "%.1f 秒", Double(ms) / 1000) }
}

enum Engine: String, CaseIterable, Identifiable {
    case ark, speech
    var id: String { rawValue }
    var title: String { self == .ark ? "豆包大模型" : "豆包实时 ASR" }
    var product: String { self == .ark ? "火山方舟" : "豆包语音" }
    var flag: String { self == .ark ? "savedArkKey" : "savedKey" }
}

enum Vault {
    private static func address(_ provider: Engine) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.yukee.shengjian." + provider.rawValue,
            kSecAttrAccount as String: provider == .ark ? "Volcengine Ark" : "Doubao Speech",
        ]
    }
    static func fetch(_ provider: Engine) throws -> String {
        var request = address(provider)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8)
        else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return key
    }
    static func save(_ provider: Engine, _ key: String) throws {
        let address = address(provider)
        var status: OSStatus
        if key.isEmpty {
            status = SecItemDelete(address as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let value = [kSecValueData as String: Data(key.utf8)]
            status = SecItemUpdate(address as CFDictionary, value as CFDictionary)
            if status == errSecItemNotFound {
                var newItem = address
                newItem[kSecValueData as String] = Data(key.utf8)
                newItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                status = SecItemAdd(newItem as CFDictionary, nil)
            }
        }
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

private struct Selection {
    let style: Style
    let prompt: String
    let delivery: Delivery
    var target: InputTarget?
    let pasteboardVersion: Int
}

final class Desk: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var page = Page.desk
    @Published var connected = false
    @Published private(set) var touchReady = false
    @Published private(set) var touchBlocked = false
    var triggerHint: String { touchReady ? "按住白圈或 BOOT" : "按住 BOOT" }
    @Published var boardMessage = "正在连接开发板"
    @Published var recording = false
    @Published var waiting = false
    @Published var work = ""
    @Published var partial = ""
    @Published var status = ""
    @Published var keyStatus = ""
    @Published var checking: Engine?
    @Published var checkNote = ""
    private var checkTicket: String?
    @Published var hotkeyOK = false
    @Published var pressed = false
    @Published var elapsed = 0
    @Published var waveform = Array(repeating: 0.0, count: 64)
    @Published var items: [Clip] = []
    @Published var showOriginal = false
    @Published var reading = false
    @Published private(set) var hasArk = false
    @Published private(set) var hasSpeech = false
    @Published var selected = Engine.ark {
        didSet {
            defaults.set(selected.rawValue, forKey: "engine")
            configure()
        }
    }
    @Published var model = "" {
        didSet {
            checkNote = ""
            defaults.set(model, forKey: "model")
            configure()
        }
    }
    @Published var hotwords = "" {
        didSet {
            defaults.set(hotwords, forKey: "hotwords")
            configure()
        }
    }
    @Published var speaker = "" {
        didSet {
            defaults.set(speaker, forKey: "speaker")
            configure()
        }
    }
    @Published var style = Style.raw {
        didSet {
            defaults.set(style.rawValue, forKey: "cloudStyle")
            configure()
        }
    }
    @Published var instruction = templates[0].1 { didSet { defaults.set(instruction, forKey: "prompt") } }
    @Published var delivery = Delivery.cursor {
        didSet {
            defaults.set(delivery.rawValue, forKey: "delivery")
            if delivery != .cursor && checkingInput { message("已取消输入框检测") }
        }
    }
    @Published private(set) var inputAllowed = false
    @Published private(set) var permissionRequested = false
    var autoCopy: Bool { delivery != .history }
    var needsInputPermission: Bool { delivery == .cursor && !inputAllowed }
    var destinationName: String? { selection?.target?.appName }
    @Published private var inputCheck: Timer?
    var checkingInput: Bool { inputCheck != nil }
    private let cursor: CursorInput
    private var confirmation: UUID?
    @Published var floatStatus = true { didSet { defaults.set(floatStatus, forKey: "floatStatus") } }
    let defaults: UserDefaults
    let board: NSPasteboard
    let base: URL
    private var arkKey = ""
    private var speechKey = ""
    private let readSecret: (Engine) throws -> String
    private let writeSecret: (Engine, String) throws -> Void
    private var timer: Timer?
    private var active: Int?
    private var selection: Selection?
    private var editTicket: String?
    private var editing: Clip?
    private var requestTicket: String?
    private var voiceTicket: String?
    private var player: AVAudioPlayer?
    private var started = false
    var notify: ((String, Bool) -> Void)?
    var stateChanged: (() -> Void)?
    var configured: Bool { selected == .ark ? hasArk : hasSpeech }
    var needsArk: Bool { style == .prompt && !hasArk }
    var ready: Bool { configured && !needsArk }
    var credentialNeeded: Engine { needsArk ? .ark : selected }
    var modelID: String {
        let value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? Self.defaultModel : value
    }
    var activeText: String {
        guard let first = items.first else { return "" }
        return showOriginal ? first.raw : first.text
    }
    var engine: String { selected.title }
    var busy: Bool { waiting || !work.isEmpty }
    var clockText: String { String(format: "%02d:%02d", elapsed / 60000, elapsed / 1000 % 60) }
    static let defaultModel = "doubao-seed-2-2-turbo-261215"
    static let defaultSpeaker = "zh_female_vv_uranus_bigtts"

    init(
        defaults: UserDefaults = .standard, board: NSPasteboard = .general,
        cursor: CursorInput = .system,
        readSecret: @escaping (Engine) throws -> String = Vault.fetch,
        writeSecret: @escaping (Engine, String) throws -> Void = Vault.save
    ) {
        self.readSecret = readSecret
        self.writeSecret = writeSecret
        self.defaults = defaults
        self.board = board
        self.cursor = cursor
        base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/ShengJian")
        model = defaults.string(forKey: "model") ?? Self.defaultModel
        selected = Engine(rawValue: defaults.string(forKey: "engine") ?? "") ?? .ark
        style = Style(rawValue: defaults.string(forKey: "cloudStyle") ?? "") ?? .raw
        instruction = defaults.string(forKey: "prompt") ?? templates[0].1
        speaker = defaults.string(forKey: "speaker") ?? Self.defaultSpeaker
        hotwords = defaults.string(forKey: "hotwords") ?? ""
        delivery = Delivery.load(defaults)
        inputAllowed = cursor.authorized()
        floatStatus = defaults.object(forKey: "floatStatus") as? Bool ?? true
        super.init()
    }

    func refreshInputPermission() {
        let granted = cursor.authorized()
        if inputAllowed != granted { inputAllowed = granted }
        if granted && permissionRequested { permissionRequested = false }
    }

    // A user-initiated, one-shot preview. Never cache the field for a take.
    func checkInput(after delay: TimeInterval = 5) {
        guard delivery == .cursor, !recording, !busy, confirmation == nil else { return }
        if checkingInput {
            message("已取消输入框检测")
            return
        }
        refreshInputPermission()
        guard inputAllowed else {
            message(CursorInput.permissionHint)
            return
        }
        message("请在 5 秒内点入目标输入框。只检查光标，不录音、不粘贴。")
        let expires = Date().addingTimeInterval(delay + 1)
        inputCheck = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] timer in
            guard let self, self.inputCheck === timer else { return }
            self.inputCheck = nil
            guard self.delivery == .cursor, !self.recording, !self.busy else { return }
            guard Date() <= expires else {
                self.message("输入框检测已过期，请重试")
                return
            }
            self.refreshInputPermission()
            switch self.cursor.capture() {
            case .field(let field): self.message("已识别 " + field.appName + " 输入框，本次未粘贴")
            case .unavailable(let why): self.message("输入框检测 · " + why)
            }
        }
    }

    func focusChanged(to pid: pid_t?) {
        // Leaving the app invalidates the pending paste even if the person switches back later.
        if case .field(let initial) = selection?.target, initial.pid != pid {
            selection?.target = .unavailable("输入位置已变化")
        }
    }

    func allowInput() {
        guard !busy && !recording else { return }
        delivery = .cursor
        refreshInputPermission()
        if !inputAllowed {
            if permissionRequested {
                CursorInput.openSettings()
            } else {
                permissionRequested = true
                CursorInput.requestPermission()
            }
        }
    }

    func loadKeys() {
        for engine in Engine.allCases where defaults.bool(forKey: engine.flag) {
            do {
                let secret = try readSecret(engine)
                if engine == .ark {
                    arkKey = secret
                    hasArk = !secret.isEmpty
                } else {
                    speechKey = secret
                    hasSpeech = !secret.isEmpty
                }
            } catch {
                keyStatus = engine.product + "钥匙串读取失败，请解锁后重试。"
            }
        }
    }

    func start(binding: String? = nil) {
        loadKeys()
        let pin =
            (try? String(contentsOf: base.appendingPathComponent("board.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        started = sj_start(binding ?? pin)
        guard started else {
            boardMessage = "听写引擎启动失败"
            return
        }
        configure()
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in self?.drain() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func shutdown() {
        inputCheck?.invalidate()
        inputCheck = nil
        confirmation = nil
        timer?.invalidate()
        stopReading()
        send(["op": "stop_edit"])
        send(["op": "exit"])
    }

    @discardableResult
    func saveKey(_ provider: Engine, _ value: String, remove: Bool = false) -> Bool {
        guard !busy && !recording else {
            keyStatus = "请先完成或取消当前听写。"
            return false
        }
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            remove
                || (!clean.isEmpty && clean.utf8.count <= 2048
                    && clean.utf8.allSatisfy({ (33...126).contains($0) }))
        else {
            keyStatus = "请填写" + provider.product + "控制台生成的 API Key。"
            return false
        }
        let secret = remove ? "" : clean
        do {
            try writeSecret(provider, secret)
            stopReading()
            let first = !hasSpeech && !hasArk
            if provider == .ark {
                arkKey = secret
                hasArk = !secret.isEmpty
            } else {
                speechKey = secret
                hasSpeech = !secret.isEmpty
            }
            defaults.set(!remove, forKey: provider.flag)
            if first && !remove { selected = provider }
            checkNote = ""
            keyStatus = remove ? "已从钥匙串移除" + provider.product + "密钥。" : provider.product + "密钥已存入 Mac 钥匙串。"
            status = ""
            configure()
            stateChanged?()
            return true
        } catch {
            keyStatus = "钥匙串保存失败，原设置未改动。"
            return false
        }
    }

    func checkConnection(_ provider: Engine, sample: Data? = nil) {
        guard started && !busy && !recording && (provider == .ark ? hasArk : hasSpeech) else { return }
        guard
            let pcm = sample
                ?? Bundle.main.url(forResource: "SpeechCheck", withExtension: "pcm").flatMap({
                    try? Data(contentsOf: $0)
                })
        else {
            checkNote = "未找到测试片段，请重新构建应用"
            return
        }
        stopReading()
        let ticket = UUID().uuidString
        checking = provider
        checkTicket = ticket
        keyStatus = ""
        work = "正在检测" + provider.product
        checkNote = work + "…"
        send(["op": "check", "provider": provider.rawValue, "ticket": ticket, "sample": pcm.base64EncodedString()])
    }
    private func configure() {
        guard started else { return }
        let voice = speaker.trimmingCharacters(in: .whitespacesAndNewlines)
        send([
            "op": "settings",
            "values": [
                "engine": selected.rawValue, "ark_key": arkKey, "model": modelID, "key": speechKey,
                "keywords": hotwords, "speaker": voice.isEmpty ? Self.defaultSpeaker : voice,
                "require_ark": style == .prompt,
            ] as [String: Any],
        ])
    }
    func send(_ object: [String: Any]) {
        guard started else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: object),
            let string = String(data: data, encoding: .utf8), sj_command(string)
        else {
            status = "指令未送达，请重新打开声笺"
            waiting = false
            return
        }
    }
    func drain() {
        for _ in 0..<64 {
            guard let p = sj_next() else { return }
            defer { sj_free(p) }
            let bytes = Data(bytes: p, count: strlen(p))
            if let event = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] { handle(event) }
        }
    }
    private func snapshot(live: Bool = false) -> Selection {
        let version = board.changeCount
        // An explicit rewrite or copying a history entry must never type into another app.
        var target: InputTarget?
        if live && delivery == .cursor {
            refreshInputPermission()
            target = cursor.capture()
        }
        return Selection(
            style: style, prompt: instruction, delivery: delivery, target: target,
            pasteboardVersion: version)
    }
    private func message(_ text: String, sticky: Bool = false) {
        if let timer = inputCheck {
            timer.invalidate()
            inputCheck = nil
        }
        confirmation = nil
        status = text
        notify?(text, sticky)
        stateChanged?()
    }
    func toggle() {
        if !recording && !ready {
            page = .speech
            message("请先设置" + credentialNeeded.product + " API Key")
            return
        }
        guard connected else {
            message(boardMessage)
            return
        }
        if recording {
            send(["op": "stop"])
            return
        }
        guard !busy else { return }
        stopReading()
        waiting = true
        let ticket = UUID().uuidString
        requestTicket = ticket
        send(["op": "start", "ticket": ticket])
    }
    func cancel() {
        if recording || waiting { send(["op": "cancel"]) }
        reset()
        message("已取消，剪贴板保持原样")
    }
    private func reset() {
        if editTicket != nil || checkTicket != nil { send(["op": "stop_edit"]) }
        if checking != nil { checkNote = "已取消检测" }
        checking = nil
        checkTicket = nil
        if let id = active { send(["op": "done", "id": id]) }
        requestTicket = nil
        active = nil
        editTicket = nil
        editing = nil
        selection = nil
        recording = false
        waiting = false
        work = ""
        partial = ""
        pressed = false
        elapsed = 0
    }
    private func store(_ clip: Clip) {
        if let index = items.firstIndex(where: { $0.id == clip.id }) {
            items[index] = clip
        } else {
            items.insert(clip, at: 0)
        }
        if items.count > 30 { items.removeLast() }
        showOriginal = false
    }
    private func finish(_ clip: Clip, _ choice: Selection) {
        store(clip)
        reset()
        guard choice.delivery != .history && autoCopy else {
            message(clip.warning.isEmpty ? "已保存到声笺列表" : clip.warning)
            return
        }
        guard board.changeCount == choice.pasteboardVersion else {
            message("剪贴板已有新内容，听写已存入列表")
            return
        }
        guard write(clip.text) else {
            message("复制失败，文字已保留在列表中")
            return
        }
        guard let target = choice.target, delivery == .cursor, clip.warning.isEmpty else {
            message(clip.warning.isEmpty ? "已复制，按 ⌘V 粘贴" : "已复制 · " + clip.warning)
            return
        }
        let version = board.changeCount
        switch cursor.paste(into: target, clipboardUnchanged: { self.board.changeCount == version }) {
        case .skipped(let why):
            message(
                board.changeCount == version
                    ? "已复制 · " + why + "，可按 ⌘V 粘贴" : "剪贴板已有新内容，听写已存入列表")
        case .posted(let field):
            let ticket = UUID()
            confirmation = ticket
            // Check cursor movement only. Never read the editor's value or send a second paste.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak self] in
                guard let self, self.confirmation == ticket, !self.recording, !self.busy else { return }
                if self.board.changeCount != version {
                    self.message("听写已存入列表，剪贴板已有新内容")
                } else if self.cursor.didInsert(into: field) {
                    self.message("已输入到 " + field.appName + " · 已复制")
                } else {
                    self.message("已复制 · 若输入框未显示，请按 ⌘V 粘贴")
                }
            }
        }
    }
    private func format(_ clip: Clip, _ choice: Selection) {
        guard choice.style != .raw else {
            finish(clip, choice)
            return
        }
        work = choice.style == .prompt ? "豆包正在整理" : "正在整理文字"
        let ticket = UUID().uuidString
        selection = choice
        editing = clip
        editTicket = ticket
        notify?(work, true)
        send([
            "op": "edit", "ticket": ticket, "mode": choice.style.rawValue, "text": clip.raw,
            "prompt": choice.prompt,
        ])
    }
    func reformatLatest() {
        guard !busy && !recording, var clip = items.first else { return }
        showOriginal = false
        if style == .raw {
            clip.text = clip.raw
            clip.style = .raw
        }
        format(clip, snapshot())
    }

    func handle(_ e: [String: Any]) {
        let id = e["id"] as? Int ?? 0
        let note = e["message"] as? String ?? ""
        let text = e["text"] as? String ?? ""
        let kind = e["type"] as? String ?? ""
        switch kind {
        case "connection":
            connected = e["connected"] as? Bool ?? false
            touchReady = connected && (e["touch"] as? String) == "ready"
            touchBlocked = connected && (e["touch"] as? String) == "blocked"
            boardMessage = note
            if !connected && (waiting || recording) {
                reset()
                message("开发板断开，已停止听写")
            }
        case "occupied":
            waiting = false
            requestTicket = nil
            message(note)
        case "begin":
            if let ticket = e["ticket"] as? String, !ticket.isEmpty && ticket != requestTicket {
                send(["op": "done", "id": id])
                return
            }
            if !work.isEmpty || active != nil {
                send(["op": "cancel"])
                send(["op": "done", "id": id])
                message("上一段还在处理，请稍后再试")
                return
            }
            stopReading()
            reset()
            active = id
            selection = snapshot(live: true)
            recording = true
            pressed = e["button"] as? Bool ?? false
            waveform = Array(repeating: 0.0, count: 64)
            let hint = pressed ? "松开" : "再按一次"
            let result = destinationName.map { "后输入到 " + $0 } ?? (delivery == .history ? "后保存" : "后复制")
            message("正在听，" + hint + result, sticky: true)
        case "meter" where id == active && recording:
            elapsed = e["ms"] as? Int ?? elapsed
            waveform.removeFirst()
            waveform.append(e["level"] as? Double ?? 0.0)
            return
        case "partial" where id == active:
            partial = text
            return
        case "decoding" where id == active:
            recording = false
            work = selected == .ark ? "豆包正在转写" : "等待豆包定稿"
            message(work, sticky: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                guard let self, self.active == id, !self.recording, self.editing == nil,
                    !self.work.isEmpty
                else { return }
                self.message("还在等豆包返回，可以取消，无需重复按键", sticky: true)
            }
        case "cancelled", "failed":
            guard active == id || (id == 0 && !recording) else { return }
            reset()
            message(note)
            if note.hasPrefix("HTTP") { checkNote = note }
        case "raw" where id == active:
            guard let choice = selection, !text.isEmpty else {
                reset()
                message("没有识别到文字")
                return
            }
            let item = Clip(
                id: UUID(), created: Date(), raw: text, text: text, style: .raw,
                source: e["source"] as? String ?? "", ms: e["ms"] as? Int ?? 0, warning: note)
            partial = ""
            format(item, choice)
        case "edited":
            guard let ticket = editTicket, ticket == e["ticket"] as? String, let choice = selection,
                var clip = editing
            else { return }
            if !note.isEmpty || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A failed rewrite must never replace a previous draft or the system clipboard.
                let isNew = !items.contains(where: { $0.id == clip.id })
                if isNew { store(clip) }
                reset()
                message((note.isEmpty ? "未生成有效文字" : note) + (isNew ? "，原文已保留，未复制" : "，已保留上一版，未复制"))
                return
            }
            clip.style = choice.style
            clip.text = text
            finish(clip, choice)
        case "checked":
            guard let provider = checking, let ticket = checkTicket, ticket == e["ticket"] as? String else {
                return
            }
            let chosen = e["model"] as? String ?? ""
            let previous = modelID
            reset()
            if !note.isEmpty || text.isEmpty {
                checkNote = note.isEmpty ? "没有收到有效转写" : note
            } else {
                if provider == .ark && !chosen.isEmpty { model = chosen }
                let action =
                    provider == .ark && previous != modelID ? "已切换到 " + modelID : provider.product + "检测通过"
                checkNote = action + " · 「" + String(text.prefix(50)) + "」"
                status = "检测通过，可开始听写"
            }
        case "audio":
            guard let ticket = voiceTicket, ticket == e["ticket"] as? String else { return }
            guard let data = e["data"] as? String, let bytes = Data(base64Encoded: data),
                let newPlayer = try? AVAudioPlayer(data: bytes)
            else {
                stopReading()
                let reason = note.isEmpty ? "音频无法播放" : note
                if page == .speech { keyStatus = reason } else { message(reason) }
                return
            }
            player = newPlayer
            newPlayer.delegate = self
            if !newPlayer.play() {
                stopReading()
                message("播放失败")
            }
        default: return
        }
        stateChanged?()
    }
    private func write(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        board.clearContents()
        return board.setString(text, forType: .string)
    }
    func copy(_ text: String) { message(write(text) ? "已复制，按 ⌘V 粘贴" : "复制失败") }
    func clear() {
        if !recording && !busy {
            stopReading()
            items.removeAll()
            showOriginal = false
            status = "已清空本次听写列表"
        }
    }
    func read(_ text: String) {
        if reading {
            stopReading()
            return
        }
        guard !text.isEmpty && !recording else { return }
        reading = true
        guard hasSpeech else {
            reading = false
            page = .speech
            keyStatus = "朗读需单独填写豆包语音 API Key。"
            return
        }
        let ticket = UUID().uuidString
        voiceTicket = ticket
        send(["op": "read", "ticket": ticket, "text": text])
    }
    func stopReading() {
        voiceTicket = nil
        if reading { send(["op": "stop_read"]) }
        reading = false
        player?.stop()
        player = nil
    }
    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        if p === player { stopReading() }
    }
}
