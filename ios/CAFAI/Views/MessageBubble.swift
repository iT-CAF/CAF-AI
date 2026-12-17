import SwiftUI
import UIKit
import AVFoundation

/// Reads replies aloud (Arabic voice when available).
@MainActor
final class Speaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    @Published private(set) var speakingID: UUID?
    private let synth = AVSpeechSynthesizer()

    override init() {
        super.init()
        synth.delegate = self
    }

    func toggle(_ id: UUID, text: String) {
        if speakingID == id { stop(); return }
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        let clean = text.replacingOccurrences(of: "[*#`_>|]", with: "", options: .regularExpression)
        let u = AVSpeechUtterance(string: clean)
        let arabic = ChatStore.containsArabic(clean)
        u.voice = AVSpeechSynthesisVoice(language: arabic ? "ar-SA" : "en-US")
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        speakingID = id
        synth.speak(u)
    }

    func stop() {
        synth.stopSpeaking(at: .immediate)
        speakingID = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speakingID = nil }
    }
}

struct MessageBubble: View {
    let message: Message
    var isStreaming: Bool
    var status: String?
    var showStats: Bool = true
    var onRegenerate: (() -> Void)?
    var onEdit: (() -> Void)?
    var onDelete: (() -> Void)?
    @State private var showThinking = false
    @State private var copied = false
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        if message.role == "user" { userBody } else { assistantBody }
    }

    private var userBody: some View {
        HStack(alignment: .top) {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                if let atts = message.attachments, !atts.isEmpty {
                    UserAttachments(attachments: atts)
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .foregroundStyle(Theme.bone)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .textSelection(.enabled)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .contextMenu {
            copyButton
            if let onEdit { Button(action: onEdit) { Label("تعديل وإعادة الإرسال", systemImage: "pencil") } }
            if let onDelete { Button(role: .destructive, action: onDelete) { Label("حذف", systemImage: "trash") } }
        }
    }

    private var assistantBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            let parts = Self.split(message.text)
            if let thinking = parts.thinking {
                Button { withAnimation(.snappy) { showThinking.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "brain")
                        Text(parts.thinkingDone ? "مراحل التفكير" : "يفكّر…")
                        Image(systemName: showThinking ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Theme.verdigris)
                }
                if showThinking {
                    Text(thinking)
                        .font(.caption)
                        .foregroundStyle(Theme.fog)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Rectangle().fill(Theme.verdigris.opacity(0.5)).frame(width: 2) }
                }
            }
            if let status {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(status).font(.footnote) }
                    .foregroundStyle(Theme.fog)
            } else if parts.answer.isEmpty && isStreaming {
                TypingDots()
            }
            if let file = message.imageFile,
               let ui = UIImage(contentsOfFile: ChatStore.imagesDir.appendingPathComponent(file).path) {
                GeneratedImageView(image: ui)
            }
            if !parts.answer.isEmpty {
                MarkdownView(text: parts.answer)
            }
            if !isStreaming && (!parts.answer.isEmpty || message.imageFile != nil) {
                actionRow(answer: parts.answer)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            copyButton
            if let onDelete { Button(role: .destructive, action: onDelete) { Label("حذف", systemImage: "trash") } }
        }
    }

    private func actionRow(answer: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 18) {
                if !answer.isEmpty {
                    Button {
                        UIPasteboard.general.string = answer
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                        .accessibilityLabel("نسخ")
                    Button { speaker.toggle(message.id, text: answer) } label: {
                        Image(systemName: speaker.speakingID == message.id ? "speaker.slash" : "speaker.wave.2")
                    }
                    .accessibilityLabel("قراءة بصوت")
                    ShareLink(item: answer) { Image(systemName: "square.and.arrow.up") }
                }
                if let onRegenerate {
                    Button(action: onRegenerate) { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("إعادة التوليد")
                }
                Spacer()
            }
            .font(.footnote)
            .foregroundStyle(Theme.fog)
            if showStats { statsLine }
        }
    }

    private var statsLine: some View {
        HStack(spacing: 8) {
            if let source = message.source {
                Label(message.model ?? source, systemImage: source == "أونلاين" ? "cloud" : "iphone")
                    .lineLimit(1)
            }
            if let st = message.stats {
                if st.tokensPerSecond > 0 {
                    Label(String(format: "%.1f رمز/ث", st.tokensPerSecond), systemImage: "bolt.fill")
                }
                if st.tokens > 0 { Text("\(st.tokens) رمز") }
                Text(String(format: "%.1fث", st.firstToken > 0 && st.tokens > 0 ? st.firstToken : st.duration))
                if !st.stop.isEmpty && st.stop != StopReason.eos.rawValue {
                    Text(st.stop).foregroundStyle(st.stop == StopReason.error.rawValue ? Theme.copper : Theme.amber)
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(Theme.fog.opacity(0.85))
        .labelStyle(CompactLabel())
    }

    private var copyButton: some View {
        Button { UIPasteboard.general.string = ChatStore.stripThinking(message.text) } label: {
            Label("نسخ", systemImage: "doc.on.doc")
        }
    }

    static func split(_ text: String) -> (thinking: String?, thinkingDone: Bool, answer: String) {
        guard let start = text.range(of: "<think>") else { return (nil, true, text) }
        let after = text[start.upperBound...]
        if let end = after.range(of: "</think>") {
            let thinking = String(after[..<end.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let answer = (String(text[..<start.lowerBound]) + String(after[end.upperBound...]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (thinking.isEmpty ? nil : thinking, true, answer)
        }
        return (String(after), false, String(text[..<start.lowerBound]))
    }
}

private struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

// MARK: - Markdown

/// Block-level Markdown renderer: headings, lists, numbered lists, quotes, tables, rules and code.
struct MarkdownView: View {
    let text: String

    enum Block: Hashable {
        case heading(Int, String)
        case paragraph(String)
        case bullet([String])
        case numbered([String])
        case quote(String)
        case code(String, String)
        case table([[String]])
        case rule
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(Self.parse(text).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let t):
            Text(Self.inline(t))
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .foregroundStyle(Theme.bone)
                .padding(.top, 4)
        case .paragraph(let t):
            Text(Self.inline(t))
                .font(.body)
                .lineSpacing(4)
                .foregroundStyle(Theme.bone)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .bullet(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(Theme.amber).frame(width: 5, height: 5).offset(y: -2)
                        Text(Self.inline(item)).lineSpacing(3).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .foregroundStyle(Theme.bone)
        case .numbered(let items):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(i + 1).").font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(Theme.amber)
                        Text(Self.inline(item)).lineSpacing(3).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .foregroundStyle(Theme.bone)
        case .quote(let t):
            Text(Self.inline(t))
                .italic()
                .foregroundStyle(Theme.fog)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.amber.opacity(0.6)).frame(width: 3) }
        case .code(let code, let lang):
            CodeBlock(code: code, lang: lang)
        case .table(let rows):
            TableBlock(rows: rows)
        case .rule:
            Divider()
        }
    }

    static func inline(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
    }

    static func parse(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var para: [String] = []
        var bullets: [String] = []
        var numbers: [String] = []
        var quote: [String] = []
        var table: [[String]] = []
        var code: [String] = []
        var inCode = false
        var lang = ""

        func flush() {
            if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            if !bullets.isEmpty { blocks.append(.bullet(bullets)); bullets = [] }
            if !numbers.isEmpty { blocks.append(.numbered(numbers)); numbers = [] }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))); quote = [] }
            if !table.isEmpty { blocks.append(.table(table)); table = [] }
        }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if inCode {
                    blocks.append(.code(code.joined(separator: "\n"), lang)); code = []; inCode = false
                } else {
                    flush(); inCode = true
                    lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            if inCode { code.append(raw); continue }
            if line.isEmpty { flush(); continue }

            if line.hasPrefix("#") {
                let level = line.prefix(while: { $0 == "#" }).count
                let title = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if level <= 6, !title.isEmpty { flush(); blocks.append(.heading(level, title)); continue }
            }
            if line == "---" || line == "***" || line == "___" { flush(); blocks.append(.rule); continue }
            if line.hasPrefix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ "-:".contains($0) }) }) { continue }
                if table.isEmpty { flush() }
                table.append(cells); continue
            }
            if line.hasPrefix(">") {
                if quote.isEmpty { flush() }
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)); continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                if bullets.isEmpty { flush() }
                bullets.append(String(line.dropFirst(2))); continue
            }
            if let dot = line.firstIndex(where: { $0 == "." || $0 == ")" }),
               line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line.index(after: dot) < line.endIndex, line[line.index(after: dot)] == " " {
                if numbers.isEmpty { flush() }
                numbers.append(String(line[line.index(dot, offsetBy: 2)...])); continue
            }
            if !bullets.isEmpty || !numbers.isEmpty || !quote.isEmpty || !table.isEmpty { flush() }
            para.append(raw)
        }
        if inCode { blocks.append(.code(code.joined(separator: "\n"), lang)) }
        flush()
        return blocks
    }
}

private struct CodeBlock: View {
    let code: String
    let lang: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(lang.isEmpty ? "code" : lang).font(.caption.monospaced()).foregroundStyle(Theme.fog)
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                } label: {
                    Label(copied ? "نُسخ" : "نسخ", systemImage: copied ? "checkmark" : "doc.on.doc").font(.caption)
                }
                .foregroundStyle(Theme.fog)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.line.opacity(0.25))
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(Theme.bone)
                    .textSelection(.enabled)
                    .padding(12)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .background(Color(uiColor: .secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line.opacity(0.6), lineWidth: 0.5))
    }
}

private struct TableBlock: View {
    let rows: [[String]]

    var body: some View {
        let columns = rows.map(\.count).max() ?? 0
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in
                            Text(MarkdownView.inline(c < row.count ? row[c] : ""))
                                .font(r == 0 ? .subheadline.weight(.semibold) : .subheadline)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .frame(minWidth: 70, alignment: .leading)
                                .background(r == 0 ? Theme.amber.opacity(0.14) : (r % 2 == 0 ? Theme.line.opacity(0.12) : .clear))
                        }
                    }
                }
            }
            .foregroundStyle(Theme.bone)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.line.opacity(0.6), lineWidth: 0.5))
        }
    }
}

struct TypingDots: View {
    @State private var phase = 0
    let timer = Timer.publish(every: 0.35, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Circle().fill(Theme.amber.opacity(phase == i ? 1 : 0.3)).frame(width: 7, height: 7)
            }
        }
        .onReceive(timer) { _ in phase = (phase + 1) % 3 }
        .padding(.vertical, 6)
    }
}

/// A generated picture with save/share actions.
struct GeneratedImageView: View {
    let image: UIImage
    @State private var saved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 340)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
            HStack(spacing: 16) {
                Button {
                    UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                    saved = true
                } label: {
                    Label(saved ? "حُفظت" : "حفظ في الصور", systemImage: saved ? "checkmark" : "square.and.arrow.down")
                }
                ShareLink(item: Image(uiImage: image), preview: SharePreview("صورة من كآف AI", image: Image(uiImage: image))) {
                    Label("مشاركة", systemImage: "square.and.arrow.up")
                }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Theme.amber)
        }
    }
}

/// Thumbnails of what the user attached.
private struct UserAttachments: View {
    let attachments: [Attachment]
    @State private var preview: UIImage?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { a in
                    if let t = a.thumbnail, let ui = UIImage(contentsOfFile: AttachmentProcessor.url(t).path) {
                        Image(uiImage: ui)
                            .resizable().scaledToFill()
                            .frame(width: a.kind == .video ? 120 : 96, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(alignment: .bottomLeading) {
                                if a.kind == .video {
                                    Label("\(a.images.count) لقطات", systemImage: "video.fill")
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(4).background(.black.opacity(0.6)).clipShape(Capsule()).padding(4)
                                        .foregroundStyle(.white)
                                }
                            }
                            .onTapGesture { preview = ui }
                    } else {
                        AttachmentChip(attachment: a)
                    }
                }
            }
        }
        .frame(maxWidth: 300, alignment: .leading)
        .sheet(item: Binding(get: { preview.map(IdentifiedImage.init) }, set: { if $0 == nil { preview = nil } })) { item in
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: item.image).resizable().scaledToFit()
            }
        }
    }
}

private struct IdentifiedImage: Identifiable {
    let image: UIImage
    var id: ObjectIdentifier { ObjectIdentifier(image) }
}
