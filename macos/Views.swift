import SwiftUI

private let ink = Color(red: 0.065, green: 0.18, blue: 0.18)
private let jade = Color(red: 0.03, green: 0.45, blue: 0.37)
private let mint = Color(red: 0.61, green: 0.94, blue: 0.81)
private let linen = Color(red: 0.974, green: 0.978, blue: 0.967)
private let quiet = Color(red: 0.34, green: 0.41, blue: 0.40)
private let line = Color.black.opacity(0.085)
private let wash = Color(red: 0.90, green: 0.95, blue: 0.923)

struct Mark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11).fill(jade)
            HStack(spacing: 3) {
                ForEach([9, 18, 24, 14, 8].indices, id: \.self) { i in
                    Capsule().fill(i == 2 ? mint : .white).frame(width: 3, height: CGFloat([9, 18, 24, 14, 8][i]))
                }
            }
        }.frame(width: 38, height: 38)
    }
}
private struct ActionStyle: ButtonStyle {
    var filled = false
    var white = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium))
            .foregroundStyle(filled ? Color.white : ink)
            .padding(.horizontal, 14).frame(height: 34)
            .background(filled ? jade : (white ? Color.white : linen), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(line))
            .opacity(enabled ? (configuration.isPressed ? 0.60 : 1) : 0.45)
            .contentShape(Rectangle())
    }
}
extension View {
    fileprivate func paper(_ inset: CGFloat = 20) -> some View {
        self.padding(inset).background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(line, lineWidth: 1))
    }
}
private struct Rail: View {
    @ObservedObject var d: Desk
    @State private var hovered: Page?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Mark()
                Text("声笺").font(.system(size: 21, weight: .bold)).tracking(1)
            }.padding(.leading, 10).padding(.bottom, 34)
            ForEach(Page.allCases, id: \.self) { item in
                if item == .writing {
                    Divider().padding(.vertical, 17).padding(.horizontal, 11)
                }
                Button {
                    d.page = item
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: item.icon).font(.system(size: 15, weight: .medium)).frame(width: 20)
                        Text(item.rawValue).font(.system(size: 14, weight: item == d.page ? .semibold : .regular))
                        Spacer()
                        if item == .clips && !d.items.isEmpty {
                            Text(String(d.items.count)).font(.system(size: 11, weight: .medium)).foregroundStyle(
                                quiet
                            ).monospacedDigit()
                        }
                    }.padding(.horizontal, 12).frame(height: 39)
                        .foregroundStyle(item == d.page ? jade : ink)
                        .background(
                            item == d.page ? wash : (hovered == item ? Color.black.opacity(0.035) : Color.clear),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).onHover { hovered = $0 ? item : nil }.padding(.bottom, 4)
            }
            Spacer()
            Button {
                d.page = .speech
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle().fill(d.connected ? jade : .orange).frame(width: 8, height: 8)
                        Text("ESP32-S3").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Image(systemName: "cable.connector").foregroundStyle(quiet)
                    }
                    Text(d.connected ? "USB 已连接  ·  16 kHz" : d.boardMessage)
                        .foregroundStyle(quiet).font(.system(size: 11)).lineLimit(3).fixedSize(
                            horizontal: false, vertical: true)
                }.padding(.horizontal, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(
                    Rectangle())
            }.buttonStyle(.plain)
        }.padding(.horizontal, 16).padding(.top, 48).padding(.bottom, 26)
            .frame(width: 190).frame(maxHeight: .infinity).background(Color.white)
            .overlay(alignment: .trailing) { Rectangle().fill(line).frame(width: 1) }
    }
}

// Decorative idle motif. The active waveform uses the board's measured RMS.
private struct Waves: View {
    let values: [Double]
    let recording: Bool
    var body: some View {
        Canvas { ctx, size in
            let n = values.count
            let stride = size.width / CGFloat(n)
            for i in 0..<n {
                let t = Double(i) / Double(n)
                let w = 0.16 + 0.84 * pow(sin(t * Double.pi), 2)
                let phase = 0.4 + 0.28 * cos(24 * t) + 0.21 * sin(42 * t) + 0.11 * sin(82 * t)
                let amp = recording ? values[i] * 1.4 : phase * w
                let h = max(3, min(size.height - 2, size.height * amp))
                let rect = CGRect(
                    x: CGFloat(i) * stride, y: (size.height - h) / 2, width: stride * 0.55, height: h)
                ctx.fill(
                    Path(roundedRect: rect, cornerRadius: 2),
                    with: .color(mint.opacity(recording ? 0.92 : 0.34 + 0.62 * w)))
            }
        }.accessibilityHidden(true)
    }
}
private struct Hero: View {
    @ObservedObject var d: Desk
    var title: String {
        if d.recording { return d.clockText }
        if !d.work.isEmpty { return d.work }
        if d.waiting { return "正在启动" }
        if !d.ready { return "连接" + d.credentialNeeded.product }
        return d.connected ? d.triggerHint + " 说话" : "等待连接开发板"
    }
    var detail: String {
        if d.recording, let name = d.destinationName {
            return (d.pressed ? "松开后" : "再次按快捷键后") + "输入到 " + name
        }
        if d.recording { return d.pressed ? "松开后完成听写" : "再次点击或按快捷键完成" }
        if !d.work.isEmpty || d.waiting { return "可以取消，剪贴板会保持原样" }
        if !d.ready {
            return d.needsArk ? "自定义 Prompt 需要方舟 API Key" : "保存 API Key 后，按住按键说话"
        }
        if !d.connected { return d.boardMessage }
        if d.touchBlocked { return "触摸未启用。请松开白圈后重新上电，或使用 BOOT。" }
        switch d.delivery {
        case .cursor:
            return d.inputAllowed ? "先点入输入框，松开后自动输入并复制" : "开启自动输入前，松开后可按 ⌘V 粘贴"
        case .clipboard: return "松开自动复制，按 ⌘V 粘贴"
        case .history: return "松开后，在下方选择要复制的文字"
        }
    }
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 25, weight: .semibold)).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(detail).font(.system(size: 13)).foregroundStyle(.white.opacity(0.75)).padding(.top, 8)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                HStack(spacing: 12) {
                    Button {
                        d.toggle()
                    } label: {
                        Label(
                            !d.ready ? "设置 API Key" : (d.recording ? "完成听写" : "开始听写"),
                            systemImage: !d.ready ? "key.fill" : (d.recording ? "stop.fill" : "mic.fill")
                        )
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(ink)
                        .padding(.horizontal, 16).frame(height: 38)
                        .background(d.recording ? Color.white : mint, in: RoundedRectangle(cornerRadius: 11))
                        .opacity((!d.ready || d.connected) && !d.busy ? 1 : 0.50)
                    }.buttonStyle(.plain).disabled((d.ready && !d.connected) || d.busy)
                    if d.recording || d.busy {
                        Button("取消") { d.cancel() }.buttonStyle(.plain).foregroundStyle(.white).keyboardShortcut(
                            .cancelAction)
                    } else if d.hotkeyOK && d.ready {
                        Text("⌃ ⌥ 空格键").font(.system(size: 12, weight: .medium)).foregroundStyle(
                            .white.opacity(0.78)
                        )
                        .help("同时按 Control、Option 和空格，开始或结束听写")
                    }
                }
            }.frame(minWidth: 228, idealWidth: 282, maxWidth: 320, alignment: .leading)
            Spacer(minLength: 0)
            Waves(values: d.waveform, recording: d.recording)
                .frame(minWidth: 158, maxWidth: 340, maxHeight: 124)
        }.padding(.horizontal, 26).padding(.vertical, 23).frame(height: 174)
            .foregroundStyle(Color.white)
            .background(
                LinearGradient(
                    colors: [ink, Color(red: 0.06, green: 0.30, blue: 0.275)], startPoint: .topLeading,
                    endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct Styles: View {
    @ObservedObject var d: Desk
    var body: some View {
        HStack(spacing: 4) {
            Text("输出").font(.system(size: 13, weight: .medium)).foregroundStyle(quiet).padding(.trailing, 8)
            ForEach(Style.allCases, id: \.self) { style in
                Button {
                    d.style = style
                } label: {
                    HStack(spacing: 6) {
                        if d.style == style {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                        }
                        Text(style.title).font(.system(size: 13, weight: d.style == style ? .semibold : .regular))
                    }.padding(.horizontal, 12).frame(height: 32)
                        .foregroundStyle(d.style == style ? jade : quiet)
                        .background(d.style == style ? wash : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }.help(style.detail).buttonStyle(.plain)
            }
            Spacer()
            Button {
                d.page = .writing
            } label: {
                Label("编辑风格", systemImage: "pencil.line")
            }
            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(jade)
        }.disabled(d.recording || d.busy)
    }
}

private struct Output: View {
    @ObservedObject var d: Desk
    var body: some View {
        let live = d.recording || d.busy
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(live ? (d.work.isEmpty ? "实时听写" : "本次听写") : "最近一次").font(.system(size: 15, weight: .semibold))
                if !live, let item = d.items.first {
                    Text(item.style.title + "  ·  " + item.length).font(.system(size: 11)).foregroundStyle(quiet)
                }
                Spacer()
                if !live, let item = d.items.first, item.style != .raw {
                    Picker("查看", selection: $d.showOriginal) {
                        Text("成稿").tag(false)
                        Text("原文").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 122)
                }
            }.frame(height: 24)
            if live || !d.items.isEmpty {
                ScrollView {
                    Text(
                        live
                            ? (d.partial.isEmpty
                                ? (!d.work.isEmpty
                                    ? d.work + "…" : (d.selected == .speech ? "正在等待识别结果…" : "松开后由豆包大模型转写。"))
                                : d.partial) : d.activeText
                    )
                    .font(.system(size: 17)).lineSpacing(6).foregroundStyle(
                        live && d.partial.isEmpty ? quiet : ink
                    )
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "text.alignleft").font(.system(size: 25, weight: .light)).foregroundStyle(
                        jade.opacity(0.66))
                    Text("听写完成后，文字会出现在这里").foregroundStyle(quiet).font(.system(size: 14))
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 12) {
                Button {
                    d.read(d.activeText)
                } label: {
                    Label(d.reading ? "停止" : "朗读", systemImage: d.reading ? "stop.circle" : "speaker.wave.2")
                }.buttonStyle(.plain).foregroundStyle(quiet).help(d.hasSpeech ? "发送当前文字给豆包语音合成" : "设置豆包语音 API Key")
                Button {
                    d.reformatLatest()
                } label: {
                    Label("重新整理", systemImage: "arrow.triangle.2.circlepath")
                }.buttonStyle(.plain).foregroundStyle(quiet).disabled(d.busy)
                    .help("用当前风格从原文重新生成")
                Spacer()
                Button {
                    d.copy(d.activeText)
                } label: {
                    Label(d.showOriginal ? "复制原文" : "复制文字", systemImage: "doc.on.doc")
                }.buttonStyle(ActionStyle(filled: true))
            }.disabled(live || d.items.isEmpty)
        }.paper()
    }
}

private struct Home: View {
    @ObservedObject var d: Desk
    var success: Bool { d.status.hasPrefix("已复制") || d.status.hasPrefix("已输入") }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Hero(d: d)
            Styles(d: d)
            Output(d: d)
            HStack(spacing: 6) {
                Image(systemName: success ? "checkmark.circle.fill" : "info.circle")
                Text(d.status.isEmpty ? "只在听写期间收音，不保存录音" : d.status)
                    .lineLimit(2).help(d.status)
                if d.delivery == .cursor && d.inputAllowed {
                    Spacer(minLength: 6)
                    Button(d.checkingInput ? "取消检测" : "检测输入框") { d.checkInput() }
                        .buttonStyle(.plain).foregroundStyle(jade).fixedSize().disabled(d.busy || d.recording)
                        .help("点一下，再切到想输入的地方。5 秒后只检查光标，不录音或粘贴。")
                }
            }.font(.system(size: 12)).foregroundStyle(success ? jade : quiet).frame(
                minHeight: 16)
        }
    }
}

private struct Shelf: View {
    @ObservedObject var d: Desk
    @State private var confirm = false
    @State private var originals: Set<UUID> = []
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("仅保留本次使用的最近 30 条听写，退出即清空。").foregroundStyle(quiet)
                Spacer()
                Button("清空列表") { confirm = true }.buttonStyle(.plain).foregroundStyle(jade)
                    .disabled(d.items.isEmpty || d.busy || d.recording)
            }.font(.system(size: 13))
            if d.items.isEmpty {
                VStack(spacing: 15) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 35, weight: .light)).foregroundStyle(
                        jade)
                    Text("还没有听写记录").font(.headline)
                    Button("去听写") { d.page = .desk }.buttonStyle(ActionStyle(filled: true))
                }.frame(maxWidth: .infinity, maxHeight: .infinity).paper()
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(d.items) { clip in
                            let raw = originals.contains(clip.id)
                            let value = raw ? clip.raw : clip.text
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text(clip.created, style: .time)
                                    Text("·  " + clip.source + "  ·  " + clip.length)
                                    Spacer()
                                    Text(raw ? "原文" : clip.style.title).foregroundStyle(jade)
                                }.foregroundStyle(quiet).font(.system(size: 12))
                                Text(value).textSelection(.enabled).font(.system(size: 16)).lineSpacing(5).frame(
                                    maxWidth: .infinity, alignment: .leading)
                                if !clip.warning.isEmpty {
                                    Text(clip.warning).font(.caption).foregroundStyle(.orange)
                                }
                                HStack {
                                    if clip.style != .raw {
                                        Button(raw ? "查看成稿" : "查看原文") {
                                            if raw { originals.remove(clip.id) } else { originals.insert(clip.id) }
                                        }.buttonStyle(.plain).foregroundStyle(jade)
                                    }
                                    Spacer()
                                    Button {
                                        d.read(value)
                                    } label: {
                                        Label(d.reading ? "停止" : "朗读", systemImage: "speaker.wave.2")
                                    }.buttonStyle(.plain).disabled(d.recording)
                                    Button {
                                        d.copy(value)
                                    } label: {
                                        Label("复制", systemImage: "doc.on.doc")
                                    }.buttonStyle(ActionStyle())
                                }
                            }.paper(17).padding(1)
                        }
                    }
                }
            }
            if !d.status.isEmpty { Text(d.status).font(.caption).foregroundStyle(quiet).lineLimit(2) }
        }.alert("清空本次听写记录？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { d.clear() }
        } message: {
            Text("系统剪贴板中的内容会保留。")
        }
    }
}
private struct Writing: View {
    @ObservedObject var d: Desk
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Style.allCases, id: \.self) { style in
                        Button {
                            d.style = style
                        } label: {
                            HStack(spacing: 13) {
                                Image(systemName: d.style == style ? "checkmark.circle.fill" : "circle").font(
                                    .system(size: 18)
                                ).foregroundStyle(d.style == style ? jade : quiet)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(style.title).font(.system(size: 14, weight: .semibold))
                                    Text(style.detail).font(.system(size: 12)).foregroundStyle(quiet).fixedSize(
                                        horizontal: false, vertical: true)
                                }
                                Spacer()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.paper()
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Text("自定义 Prompt").font(.headline)
                        Spacer()
                        if d.hasArk {
                            Label("豆包大模型 · 云端整理", systemImage: "cloud").font(.caption).foregroundStyle(jade)
                        } else {
                            Button("设置方舟 API Key") { d.page = .speech }.buttonStyle(.plain).font(.caption)
                                .foregroundStyle(jade)
                        }
                    }
                    HStack(spacing: 8) {
                        ForEach(templates.indices, id: \.self) { index in
                            Button(templates[index].0) {
                                d.instruction = templates[index].1
                                d.style = .prompt
                            }
                            .buttonStyle(ActionStyle()).help(templates[index].1)
                        }
                    }
                    TextEditor(text: $d.instruction).font(.system(size: 15)).lineSpacing(5)
                        .scrollContentBackground(.hidden)
                        .frame(height: 92).padding(10).background(linen, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(line))
                        .accessibilityLabel("自定义文字风格提示词")
                    HStack {
                        Text("自动保存。仅自定义模式会向方舟发送原文与 Prompt。").font(.caption).foregroundStyle(quiet)
                        Spacer()
                        Text("\(d.instruction.count) / 600").font(.caption).foregroundStyle(
                            d.instruction.count > 600 ? .red : quiet)
                    }
                    HStack {
                        Text("模型可能改变原意，请核对数字和专名。").font(.caption).foregroundStyle(quiet)
                        Spacer()
                        Button("用于上一条听写") {
                            if d.needsArk {
                                d.page = .speech
                                return
                            }
                            d.page = .desk
                            d.reformatLatest()
                        }
                        .buttonStyle(ActionStyle(filled: true)).disabled(d.items.isEmpty || d.busy || d.recording)
                    }
                }.paper()
            }.padding(1).disabled(d.recording || d.busy)
        }
    }
}

private struct CredentialForm: View {
    @ObservedObject var d: Desk
    let provider: Engine
    @State private var entered = ""
    @State private var remove = false
    var saved: Bool { provider == .ark ? d.hasArk : d.hasSpeech }
    var link: URL {
        URL(
            string: provider == .ark
                ? "https://ark.volcengine.com/region:cn-beijing/apikey"
                : "https://console.volcengine.com/speech/new/setting/apikeys")!
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: provider == .ark ? "cloud.fill" : "waveform")
                Text(provider == .ark ? "火山方舟 · 豆包大模型" : "豆包语音 · 实时识别与朗读")
                    .font(.headline)
                Spacer()
                if saved {
                    Label("已保存", systemImage: "checkmark.shield.fill").font(.caption)
                } else {
                    Link(destination: link) {
                        Label("获取 API Key", systemImage: "arrow.up.right.square")
                    }.font(.caption)
                }
            }.foregroundStyle(jade)
            Text(
                provider == .ark
                    ? "一个方舟 Key 即可完成转写和 Prompt 整理。松开按键后，整段音频发给豆包转写。"
                    : "需要边说边出字或朗读时再填写。实时 ASR 会在录音期间上传音频，TTS 只在点击朗读时发送文字。"
            )
            .foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true).font(.system(size: 13))
            HStack(spacing: 10) {
                SecureField(saved ? "输入新 Key 以替换" : provider.product + " API Key", text: $entered)
                    .textFieldStyle(.roundedBorder).onSubmit { commit() }
                Button(saved ? "更新" : "保存密钥") { commit() }.buttonStyle(ActionStyle(filled: true))
                    .disabled(entered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if saved { Button("移除") { remove = true }.buttonStyle(.plain).foregroundStyle(quiet) }
            }
            if provider == .ark {
                HStack(spacing: 10) {
                    Text("模型 ID").font(.caption).foregroundStyle(quiet)
                    TextField(Desk.defaultModel, text: $d.model).textFieldStyle(.roundedBorder)
                        .help("填写支持音频理解的豆包模型 ID 或方舟接入点 ID")
                    Menu("选择模型") {
                        Button("Seed 2.2 Turbo（默认）") { d.model = Desk.defaultModel }
                        Button("Seed 2.1 Lite") { d.model = "doubao-seed-2-1-lite-260915" }
                        Button("Seed 2.0 Lite") { d.model = "doubao-seed-2-0-lite-260428" }
                        Button("Seed 2.0 Mini") { d.model = "doubao-seed-2-0-mini-260428" }
                    }.menuStyle(.borderlessButton).fixedSize().font(.caption).foregroundStyle(jade)
                }
            } else {
                HStack(spacing: 10) {
                    Text("音色 ID").font(.caption).foregroundStyle(quiet)
                    TextField(Desk.defaultSpeaker, text: $d.speaker).textFieldStyle(.roundedBorder)
                    Button(d.reading ? "停止" : "试听") { d.read("你好，这里是声笺。") }
                        .buttonStyle(ActionStyle())
                }.disabled(!d.hasSpeech)
            }
            if saved {
                HStack(spacing: 10) {
                    Button(provider == .ark ? "检测可用模型" : "检测实时 ASR") { d.checkConnection(provider) }
                        .buttonStyle(ActionStyle())
                    Text(provider == .ark ? "用 2 秒合成语音检测，自动选用首个可用的内置模型。可能计费。" : "用 2 秒合成语音检查实时识别权限。可能计费。")
                        .font(.caption).foregroundStyle(quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.disabled(d.busy || d.recording).paper(17)
            .alert("移除" + provider.product + "密钥？", isPresented: $remove) {
                Button("取消", role: .cancel) {}
                Button("移除", role: .destructive) { if d.saveKey(provider, "", remove: true) { entered = "" } }
            } message: {
                Text("已保存的密钥会从 Mac 钥匙串移除。")
            }
    }
    private func commit() { if d.saveKey(provider, entered) { entered = "" } }
}

private struct DeliverySettings: View {
    @ObservedObject var d: Desk
    var detail: String {
        switch d.delivery {
        case .cursor:
            if !d.inputAllowed {
                return "在系统设置 › 隐私与安全性 › 辅助功能中允许「声笺」。授权前只复制文字。"
            }
            return "先点入输入框，再" + d.triggerHint + "。松开后自动粘贴并保留剪贴板副本，不按回车。换了输入框或选中文字时只复制。"
        case .clipboard: return "听写完成后复制到 Mac 剪贴板，按 ⌘V 粘贴。"
        case .history: return "只存入声笺的剪贴板列表，保留 Mac 剪贴板原有内容。"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("听写完成后").font(.headline)
                Spacer()
                Picker("听写完成后", selection: $d.delivery) {
                    ForEach(Delivery.allCases) { mode in Text(mode.title).tag(mode) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 300)
            }
            HStack(spacing: 14) {
                Text(detail).font(.system(size: 13)).foregroundStyle(quiet)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if d.needsInputPermission {
                    Button(d.permissionRequested ? "打开系统设置" : "允许辅助功能") { d.allowInput() }
                        .buttonStyle(ActionStyle(filled: true))
                } else if d.delivery == .cursor {
                    Label("已授权", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(jade)
                }
            }
        }.disabled(d.busy || d.recording).paper(17)
    }
}

private struct DeliveryMenu: View {
    @ObservedObject var d: Desk
    var body: some View {
        Group {
            if d.needsInputPermission && d.ready {
                Button {
                    d.allowInput()
                } label: {
                    Label(d.permissionRequested ? "打开系统设置" : "开启自动输入", systemImage: "text.cursor")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 11).frame(height: 30)
                        .background(wash, in: RoundedRectangle(cornerRadius: 9))
                }.buttonStyle(.plain).help("允许声笺使用辅助功能，把听写结果粘贴到光标处")
            } else {
                Menu {
                    Picker("听写完成后", selection: $d.delivery) {
                        ForEach(Delivery.allCases) { mode in
                            Label(mode.title, systemImage: mode.icon).tag(mode)
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Label(d.delivery.title, systemImage: d.delivery.icon)
                }.menuStyle(.borderlessButton).fixedSize().font(.system(size: 13, weight: .medium))
            }
        }.disabled(d.busy || d.recording).foregroundStyle(jade)
    }
}

private struct Preferences: View {
    @ObservedObject var d: Desk
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("听写方式").font(.system(size: 14, weight: .semibold))
                    Picker("听写方式", selection: $d.selected) {
                        ForEach(Engine.allCases) { p in Text(p.title).tag(p) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 288)
                        .disabled(d.busy || d.recording)
                    Spacer()
                    Button("去听写") { d.page = .desk }.buttonStyle(ActionStyle(filled: true)).disabled(!d.ready)
                }
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "lock.shield")
                    Text("密钥只存入 Mac 钥匙串。按所选服务上传音频和热词，费用以火山引擎账户为准。").fixedSize(horizontal: false, vertical: true)
                }.font(.caption).foregroundStyle(quiet)
                if !d.keyStatus.isEmpty {
                    Text(d.keyStatus).font(.system(size: 13, weight: .medium)).foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !d.checkNote.isEmpty {
                    HStack(alignment: .top) {
                        Text(d.checkNote).font(.system(size: 13, weight: .medium)).foregroundStyle(ink)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer()
                        if d.checking != nil {
                            Button("取消检测") { d.cancel() }.buttonStyle(.plain).foregroundStyle(jade)
                        }
                    }.padding(12).background(wash, in: RoundedRectangle(cornerRadius: 10))
                }
                if d.ready { DeliverySettings(d: d) }
                CredentialForm(d: d, provider: .ark)
                if !d.ready { DeliverySettings(d: d) }
                CredentialForm(d: d, provider: .speech)
                VStack(alignment: .leading, spacing: 13) {
                    Text("听写偏好").font(.headline)
                    TextField("专有名词与热词，用逗号隔开，例如 ESP32、Codex", text: $d.hotwords)
                        .textFieldStyle(.roundedBorder).disabled(d.recording || d.busy)
                    Toggle("在其他应用中显示听写提示", isOn: $d.floatStatus)
                    Divider()
                    HStack {
                        Text("全局快捷键").foregroundStyle(quiet)
                        Spacer()
                        Text(d.hotkeyOK ? "Control + Option + 空格" : "快捷键注册失败，请使用实体按键或听写按钮")
                    }
                    HStack {
                        Text("开发板").foregroundStyle(quiet)
                        Spacer()
                        Text(d.connected ? "ESP32-S3  ·  USB  ·  16 kHz 单声道" : d.boardMessage)
                    }
                }.paper(17)
            }.toggleStyle(.switch).tint(jade).padding(1)
        }
    }
}

struct MainView: View {
    @ObservedObject var d: Desk
    var body: some View {
        HStack(spacing: 0) {
            Rail(d: d)
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text(d.page.rawValue).font(.system(size: 23, weight: .semibold))
                    Spacer()
                    if d.page == .desk {
                        DeliveryMenu(d: d).padding(.trailing, 12)
                        Button {
                            d.page = .speech
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "cloud")
                                Text(d.engine)
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }.font(.system(size: 13, weight: .medium)).foregroundStyle(quiet)
                        }.buttonStyle(.plain).help("打开语音设置")
                    }
                }.frame(height: 32)
                switch d.page {
                case .desk: Home(d: d)
                case .clips: Shelf(d: d)
                case .writing: Writing(d: d)
                case .speech: Preferences(d: d)
                }
            }.padding(.top, 37).padding(.horizontal, 30).padding(.bottom, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(ink).frame(minWidth: 830, minHeight: 605)
        .background(linen).ignoresSafeArea().environment(\.colorScheme, .light).tint(jade)
    }
}
