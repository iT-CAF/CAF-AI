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
    var onRegenerate: (() -> Void)?
    @State private var showThinking = false
    @ObservedObject private var speaker = Speaker.shared

    var body: some View {
        if message.role == "user" {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    if let atts = message.attachments, !atts.isEmpty {
                        UserAttachments(attachments: atts)
                    }
                    if !message.text.isEmpty {
                        Text(message.text)
                            .foregroundStyle(Theme.graphite)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Theme.amber)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .textSelection(.enabled)
                    }
                }
                Spacer(minLength: 40)
            }
            .contextMenu { copyButton }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                let parts = Self.split(message.text)
                if let thinking = parts.thinking {
                    Button { withAnimation { showThinking.toggle() } } label: {
                        Label(parts.thinkingDone ? "فكّر" : "يفكّر…", systemImage: "brain")
                            .font(.caption)
                            .foregroundStyle(Theme.verdigris)
                    }
                    if showThinking {
                        Text(thinking).font(.caption).foregroundStyle(Theme.fog)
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
                    MarkdownText(text: parts.answer)
                }
                if !isStreaming && (!parts.answer.isEmpty || message.imageFile != nil) {
                    HStack(spacing: 16) {
                        if !parts.answer.isEmpty {
                            Button { UIPasteboard.general.string = parts.answer } label: { Image(systemName: "doc.on.doc") }
                        }
                        if !parts.answer.isEmpty {
                            Button { speaker.toggle(message.id, text: parts.answer) } label: {
                                Image(systemName: speaker.speakingID == message.id ? "speaker.slash" : "speaker.wave.2")
                            }
                            ShareLink(item: parts.answer) { Image(systemName: "square.and.arrow.up") }
                        }
                        if let onRegenerate {
                            Button(action: onRegenerate) { Image(systemName: "arrow.clockwise") }
                        }
                        Spacer()
                        if let source = message.source {
                            Label((message.model.map { $0 + " · " } ?? "") + source,
                                  systemImage: source == "أونلاين" ? "cloud" : "iphone")
                                .font(.caption2)
                                .lineLimit(1)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.fog)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contextMenu { copyButton }
        }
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

/// Renders paragraphs with inline Markdown and fenced code blocks.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .code(let code, let lang):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(lang.isEmpty ? "code" : lang).font(.caption2.monospaced()).foregroundStyle(Theme.fog)
                            Spacer()
                            Button { UIPasteboard.general.string = code } label: {
                                Image(systemName: "doc.on.doc").font(.caption)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Theme.line.opacity(0.5))
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(code)
                                .font(.system(.footnote, design: .monospaced))
                                .foregroundStyle(Theme.bone)
                                .textSelection(.enabled)
                                .padding(10)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .cafCard()
                case .text(let t):
                    Text(Self.attributed(t))
                        .foregroundStyle(Theme.bone)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    enum Block { case text(String), code(String, String) }

    private var blocks: [Block] {
        var result: [Block] = []
        var buffer: [String] = []
        var inCode = false
        var lang = ""
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCode {
                    result.append(.code(buffer.joined(separator: "\n"), lang))
                    buffer = []; inCode = false
                } else {
                    if !buffer.isEmpty { result.append(.text(buffer.joined(separator: "\n"))) }
                    buffer = []; inCode = true
                    lang = line.trimmingCharacters(in: .whitespaces).dropFirst(3).trimmingCharacters(in: .whitespaces)
                }
            } else {
                buffer.append(line)
            }
        }
        if !buffer.isEmpty { result.append(inCode ? .code(buffer.joined(separator: "\n"), lang) : .text(buffer.joined(separator: "\n"))) }
        return result
    }

    static func attributed(_ s: String) -> AttributedString {
        // Turn "# Title" into bold lines and "- item" into bullets, keep inline markdown.
        let lines = s.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                return "**\(title)**"
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") { return "• " + String(trimmed.dropFirst(2)) }
            return line
        }
        let joined = lines.joined(separator: "\n")
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: joined, options: opts)) ?? AttributedString(joined)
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
                .frame(maxWidth: 320)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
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
            .font(.footnote)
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
