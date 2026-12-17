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
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !network.isOnline {
                    Label("بدون إنترنت — يعمل على الجهاز", systemImage: "wifi.slash")
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(Theme.amber.opacity(0.15))
                        .foregroundStyle(Theme.amber)
                }
                messagesList
                if let err = store.errorText {
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(err).frame(maxWidth: .infinity, alignment: .leading)
                        Button { store.errorText = nil } label: { Image(systemName: "xmark") }
                    }
                    .font(.footnote)
                    .foregroundStyle(Theme.copper)
                    .padding(10)
                    .background(Theme.copper.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                }
                inputArea
            }
            .background(Theme.graphite.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHistory = true } label: { Image(systemName: "line.3.horizontal") }
                }
                ToolbarItem(placement: .principal) {
                    Button { showPicker = true } label: {
                        HStack(spacing: 6) {
                            Image("Logo").resizable().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 5))
                            VStack(spacing: 0) {
                                Text("كآف AI").font(.headline).foregroundStyle(Theme.bone)
                                HStack(spacing: 4) {
                                    Circle().fill(isRemote ? Theme.verdigris : Theme.amber).frame(width: 6, height: 6)
                                    Text(providers.displayName(currentRef))
                                        .font(.caption2)
                                        .foregroundStyle(currentRef == nil ? Theme.copper : Theme.fog)
                                        .lineLimit(1)
                                }
                            }
                            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(Theme.fog)
                        }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    Button { store.newConversation() } label: { Image(systemName: "square.and.pencil") }
                        .disabled(store.isGenerating)
                }
            }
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

    private var currentRef: ModelRef? {
        if let r = providers.chatModel { return r }
        if let m = models.activeModel { return ModelRef(kind: .local, model: m.id) }
        return nil
    }

    private var isRemote: Bool { currentRef?.kind == .remote && network.isOnline }

    private var messages: [Message] { store.current?.messages ?? [] }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 16) {
                    if messages.isEmpty { EmptyState(onPick: { s, image in input = s; imageMode = image; focused = true }) }
                    ForEach(messages) { msg in
                        MessageBubble(message: msg,
                                      isStreaming: store.isGenerating && msg.id == messages.last?.id,
                                      status: msg.id == messages.last?.id ? store.status : nil,
                                      onRegenerate: msg.id == messages.last?.id && msg.role == "assistant" && !store.isGenerating
                                        ? { store.regenerate() } : nil)
                            .id(msg.id)
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.text) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.last?.imageFile) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: messages.count) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: store.currentID) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    // MARK: Input

    private var inputArea: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty || processing {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(attachments) { a in
                            AttachmentChip(attachment: a) { attachments.removeAll { $0.id == a.id } }
                        }
                        if processing { ProgressView().padding(.horizontal) }
                    }
                    .padding(.horizontal, 12)
                }
            }
            if imageMode {
                HStack {
                    Label("وضع توليد الصور · \(providers.imageModel.map { providers.displayName($0) } ?? "تلقائي")", systemImage: "wand.and.stars")
                    Spacer()
                    Button { imageMode = false } label: { Image(systemName: "xmark.circle.fill") }
                }
                .font(.caption)
                .foregroundStyle(Theme.verdigris)
                .padding(.horizontal, 16)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button { showPhotos = true } label: { Label("صور وفيديو", systemImage: "photo.on.rectangle") }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: { Label("الكاميرا", systemImage: "camera") }
                    }
                    Button { showFiles = true } label: { Label("ملف (PDF، نص، فيديو)", systemImage: "doc") }
                    Divider()
                    Button { imageMode.toggle() } label: {
                        Label(imageMode ? "إلغاء توليد الصور" : "توليد صورة", systemImage: "wand.and.stars")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(Theme.slate)
                        .foregroundStyle(Theme.bone)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Theme.line))
                }

                TextField(imageMode ? "صف الصورة اللي تبغاها…" : "اسأل كآف AI…", text: $input, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(Theme.bone)
                    .background(Theme.slate)
                    .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).stroke(imageMode ? Theme.verdigris : Theme.line))

                if store.isGenerating {
                    Button { store.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 16, weight: .bold))
                            .frame(width: 42, height: 42)
                            .background(Theme.copper)
                            .foregroundStyle(Theme.graphite)
                            .clipShape(Circle())
                    }
                } else {
                    Button { send() } label: {
                        Image(systemName: imageMode ? "wand.and.stars" : "arrow.up")
                            .font(.system(size: 18, weight: .bold))
                            .frame(width: 42, height: 42)
                            .background(canSend ? (imageMode ? Theme.verdigris : Theme.amber) : Theme.line)
                            .foregroundStyle(Theme.graphite)
                            .clipShape(Circle())
                    }
                    .disabled(!canSend)
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 10)
        .background(Theme.graphite)
        .overlay(Rectangle().fill(Theme.line).frame(height: 1), alignment: .top)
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
        .background(Theme.slate)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        .foregroundStyle(Theme.bone)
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
            Image("Logo").resizable().frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 40)
            Text("كآف AI").font(.title.bold()).foregroundStyle(Theme.bone)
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
                        .padding(12)
                        .cafCard()
                    }
                }
            }
            .padding(.top, 8)
        }
    }
}
