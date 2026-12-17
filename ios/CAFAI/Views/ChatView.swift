import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var models: ModelManager
    @EnvironmentObject var providers: ProviderStore
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var network = NetworkMonitor.shared
    @State private var input = ""
    @State private var imageMode = false
    @State private var attachments: [Attachment] = []
    @State private var processing = false
    @State private var showPicker = false
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showCamera = false
    @State private var editing: Message?
    @FocusState private var focused: Bool
    @Namespace private var glassNS

    var body: some View {
        NavigationStack {
            messagesList
                .background(AppBackdrop())
                .safeAreaInset(edge: .bottom, spacing: 0) { composer }
                .safeAreaInset(edge: .top, spacing: 0) { banners }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                .sheet(isPresented: $showPicker) { ModelPickerView() }
                .sheet(isPresented: $showSettings) { SettingsView() }
                .sheet(isPresented: $showHistory) { HistoryView() }
                .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 6,
                              matching: .any(of: [.images, .videos]))
                .fileImporter(isPresented: $showFiles,
                              allowedContentTypes: [.pdf, .plainText, .text, .image, .movie, .json, .commaSeparatedText, .sourceCode],
                              allowsMultipleSelection: true) { result in
                    if case .success(let urls) = result { Task { await addFiles(urls) } }
                }
                .fullScreenCover(isPresented: $showCamera) {
                    CameraPicker { image in
                        if let file = AttachmentProcessor.storeImage(image) {
                            attachments.append(Attachment(kind: .image, name: "صورة", images: [file]))
                        }
                    }
                    .ignoresSafeArea()
                }
                .onChange(of: photoItems) { Task { await addPhotos() } }
                .onAppear {
                    if models.installed.isEmpty && providers.remoteChatModels.isEmpty { showPicker = true }
                }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showHistory = true } label: { Image(systemName: "sidebar.left") }
                .accessibilityLabel("المحادثات")
        }
        ToolbarItem(placement: .principal) {
            Button { showPicker = true } label: {
                HStack(spacing: 6) {
                    Circle().fill(isRemote ? Theme.verdigris : Theme.amber).frame(width: 7, height: 7)
                    VStack(spacing: 0) {
                        Text(providers.displayName(currentRef))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(currentRef == nil ? Theme.copper : Theme.bone)
                            .lineLimit(1)
                        Text(isRemote ? "سحابي" : "على الجهاز").font(.caption2).foregroundStyle(Theme.fog)
                    }
                    Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(Theme.fog)
                }
                .frame(maxWidth: 220)
            }
            .accessibilityLabel("اختيار النموذج")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("الإعدادات")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { store.newConversation() } label: { Image(systemName: "square.and.pencil") }
                .disabled(store.isGenerating)
                .accessibilityLabel("محادثة جديدة")
        }
    }

    @ViewBuilder
    private var banners: some View {
        VStack(spacing: 6) {
            if !network.isOnline {
                Label("بدون إنترنت — يعمل على الجهاز", systemImage: "wifi.slash")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .liquidGlass(Capsule(), tint: Theme.amber.opacity(0.4))
            }
            if let err = store.errorText {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.copper)
                    Text(err).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    Button { withAnimation { store.errorText = nil } } label: { Image(systemName: "xmark").font(.footnote.weight(.bold)) }
                        .foregroundStyle(Theme.fog)
                }
                .padding(12)
                .liquidGlass(RoundedRectangle(cornerRadius: 18, style: .continuous), tint: Theme.copper.opacity(0.25))
                .padding(.horizontal, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 4)
        .animation(.snappy, value: store.errorText)
    }

    private var currentRef: ModelRef? {
        if let r = providers.chatModel { return r }
        if let m = models.activeModel { return ModelRef(kind: .local, model: m.id) }
        return nil
    }

    private var isRemote: Bool { currentRef?.kind == .remote && network.isOnline }

    private var messages: [Message] { store.current?.messages ?? [] }

    // MARK: Messages

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 22) {
                    if messages.isEmpty {
                        EmptyState(onPick: { s, image in input = s; imageMode = image; focused = true })
                    }
                    if let c = store.current, c.summary != nil {
                        Label("لُخّصت الرسائل الأقدم تلقائيًا للحفاظ على السياق", systemImage: "rectangle.compress.vertical")
                            .font(.caption2).foregroundStyle(Theme.fog)
                    }
                    ForEach(messages) { msg in
                        let isLast = msg.id == messages.last?.id
                        MessageBubble(message: msg,
                                      isStreaming: store.isGenerating && isLast,
                                      status: isLast ? store.status : nil,
                                      showStats: settings.showStats,
                                      onRegenerate: isLast && msg.role == "assistant" && !store.isGenerating
                                        ? { store.regenerate() } : nil,
                                      onEdit: msg.role == "user" && !store.isGenerating ? { editing = msg } : nil,
                                      onDelete: !store.isGenerating ? { store.deleteMessage(msg.id) } : nil)
                            .id(msg.id)
                    }
                    Color.clear.frame(height: 2).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .softScrollEdges()
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.text) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.last?.imageFile) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: messages.count) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: store.currentID) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .sheet(item: $editing) { m in
            EditMessageSheet(original: m.text) { text in store.editAndResend(m.id, text: text) }
        }
    }

    // MARK: Composer (Liquid Glass)

    private var composer: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty || processing {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { a in
                            AttachmentChip(attachment: a) { attachments.removeAll { $0.id == a.id } }
                        }
                        if processing { ProgressView().padding(.horizontal) }
                    }
                    .padding(.horizontal, 16)
                }
            }
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    presetMenu
                    if imageMode {
                        Button { withAnimation(.snappy) { imageMode = false } } label: {
                            Label(providers.imageModel.map { providers.displayName($0) } ?? "توليد صورة", systemImage: "wand.and.stars")
                                .font(.caption.weight(.semibold)).lineLimit(1)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                        }
                        .foregroundStyle(Theme.verdigris)
                        .liquidGlass(Capsule(), tint: Theme.verdigris.opacity(0.25), interactive: true)
                    }
                    Spacer(minLength: 0)
                    ContextMeter(used: store.contextUsed, limit: store.contextLimit)
                }
                .padding(.horizontal, 16)
            }
            GlassGroup(spacing: 10) {
                HStack(alignment: .bottom, spacing: 10) {
                    attachMenu
                    TextField(imageMode ? "صف الصورة اللي تبغاها…" : "اسأل كآف AI…", text: $input, axis: .vertical)
                        .lineLimit(1...7)
                        .focused($focused)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .frame(minHeight: 46)
                        .liquidGlass(RoundedRectangle(cornerRadius: 23, style: .continuous))
                    sendButton
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var presetMenu: some View {
        Menu {
            ForEach(Preset.all) { p in
                Button { store.setPreset(p.id) } label: {
                    Label(p.name, systemImage: store.currentPreset.id == p.id ? "checkmark" : p.icon)
                }
            }
        } label: {
            Label(store.currentPreset.name, systemImage: store.currentPreset.icon)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .foregroundStyle(Theme.bone)
                .liquidGlass(Capsule(), interactive: true)
        }
        .accessibilityLabel("قالب المساعد")
    }

    private var attachMenu: some View {
        Menu {
            Button { showPhotos = true } label: { Label("صور وفيديو", systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { showCamera = true } label: { Label("الكاميرا", systemImage: "camera") }
            }
            Button { showFiles = true } label: { Label("ملف (PDF، نص، فيديو)", systemImage: "doc") }
            Divider()
            Button { withAnimation(.snappy) { imageMode.toggle() } } label: {
                Label(imageMode ? "إلغاء توليد الصور" : "توليد صورة", systemImage: "wand.and.stars")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Theme.bone)
                .frame(width: 46, height: 46)
                .liquidGlass(Circle(), interactive: true)
        }
        .accessibilityLabel("إرفاق")
    }

    @ViewBuilder
    private var sendButton: some View {
        if store.isGenerating {
            Button { store.stop() } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .liquidGlass(Circle(), tint: Theme.copper, interactive: true)
            }
            .accessibilityLabel("إيقاف")
        } else {
            Button { send() } label: {
                Image(systemName: imageMode ? "wand.and.stars" : "arrow.up")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(canSend ? .white : Theme.fog)
                    .frame(width: 46, height: 46)
                    .liquidGlass(Circle(), tint: canSend ? (imageMode ? Theme.verdigris : Theme.amber) : nil, interactive: true)
            }
            .disabled(!canSend)
            .accessibilityLabel("إرسال")
        }
    }

    private var canSend: Bool {
        !processing && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private func send() {
        let text = input
        let files = attachments
        input = ""
        attachments = []
        store.send(text, attachments: files, imageMode: imageMode)
        imageMode = false
    }

    private func addPhotos() async {
        let items = photoItems
        guard !items.isEmpty else { return }
        photoItems = []
        processing = true
        defer { processing = false }
        for item in items {
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }),
               let movie = try? await item.loadTransferable(type: MovieFile.self) {
                if let a = await AttachmentProcessor.video(at: movie.url) { attachments.append(a) }
                try? FileManager.default.removeItem(at: movie.url)
            } else if let data = try? await item.loadTransferable(type: Data.self),
                      let a = AttachmentProcessor.image(from: data) {
                attachments.append(a)
            }
        }
    }

    private func addFiles(_ urls: [URL]) async {
        processing = true
        defer { processing = false }
        for u in urls {
            if let a = await AttachmentProcessor.file(at: u) { attachments.append(a) }
        }
    }
}

/// LM Studio-style context usage indicator.
struct ContextMeter: View {
    let used: Int
    let limit: Int

    private var ratio: Double { limit > 0 ? min(Double(used) / Double(limit), 1) : 0 }
    private var color: Color { ratio > 0.9 ? Theme.copper : ratio > 0.7 ? Theme.amber : Theme.verdigris }

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 3)
                Circle().trim(from: 0, to: ratio).stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 14, height: 14)
            Text("\(Self.short(used)) / \(Self.short(limit))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.fog)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .liquidGlass(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("السياق المستخدم \(used) من \(limit) رمز")
    }

    static func short(_ n: Int) -> String {
        n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)"
    }
}

struct EditMessageSheet: View {
    let original: String
    var onSend: (String) -> Void
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .padding()
                .navigationTitle("تعديل الرسالة")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("إرسال") { onSend(text); dismiss() }
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .onAppear { text = original }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Video from the photo library, copied to a temp file.
struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return MovieFile(url: copy)
        }
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if let t = attachment.thumbnail, let ui = UIImage(contentsOfFile: AttachmentProcessor.url(t).path) {
                Image(uiImage: ui).resizable().scaledToFill().frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .bottomTrailing) {
                        if attachment.kind == .video {
                            Image(systemName: "play.fill").font(.system(size: 9)).padding(2).background(.black.opacity(0.6)).clipShape(Circle())
                        }
                    }
            } else {
                Image(systemName: "doc.text").frame(width: 34, height: 34).background(Theme.line).clipShape(RoundedRectangle(cornerRadius: 6))
            }
            Text(attachment.name).font(.caption2).lineLimit(1).frame(maxWidth: 110)
            if let onRemove {
                Button(action: onRemove) { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.fog) }
            }
        }
        .padding(5)
        .padding(.trailing, 4)
        .foregroundStyle(Theme.bone)
        .liquidGlass(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Camera capture through UIImagePickerController.
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}

private struct EmptyState: View {
    var onPick: (String, Bool) -> Void
    private let suggestions: [(icon: String, text: String, image: Bool)] = [
        ("text.bubble", "اكتب لي تغريدة عن القهوة العربية", false),
        ("wand.and.stars", "ارسم فنجان قهوة عربية بجانب دلّة، بأسلوب فني", true),
        ("photo", "أرفق صورة أو فيديو من زر + واسألني عنه", false),
        ("chevron.left.forwardslash.chevron.right", "اكتب دالة Swift ترتّب قائمة أسماء", false),
    ]

    var body: some View {
        VStack(spacing: 18) {
            Image("Logo").resizable().frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: Theme.amber.opacity(0.35), radius: 24, y: 8)
                .padding(.top, 36)
            Text("كآف AI").font(.largeTitle.bold()).foregroundStyle(Theme.bone)
            Text("محادثة، فهم الصور والفيديو، توليد صور، وقراءة الملفات — أونلاين بأقوى النماذج أو بدون إنترنت على جهازك.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.fog)
                .padding(.horizontal, 26)
            VStack(spacing: 10) {
                ForEach(suggestions, id: \.text) { s in
                    Button { onPick(s.image ? String(s.text.dropFirst(5)) : s.text, s.image) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: s.icon).foregroundStyle(Theme.amber).frame(width: 22)
                            Text(s.text).font(.callout).foregroundStyle(Theme.bone).multilineTextAlignment(.leading)
                            Spacer()
                        }
                        .padding(14)
                        .cafCard()
                    }
                }
            }
            .padding(.top, 8)
        }
    }
}
