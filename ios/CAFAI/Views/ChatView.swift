import SwiftUI

struct ChatView: View {
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var models: ModelManager
    @EnvironmentObject var settings: AppSettings
    @ObservedObject private var network = NetworkMonitor.shared
    @State private var input = ""
    @State private var imageMode = false
    @State private var showModels = false
    @State private var showSettings = false
    @State private var showHistory = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messagesList
                if let err = store.errorText {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(Theme.copper)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                inputBar
            }
            .background(Theme.graphite.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showHistory = true } label: { Image(systemName: "line.3.horizontal") }
                }
                ToolbarItem(placement: .principal) {
                    Button { showModels = true } label: {
                        HStack(spacing: 6) {
                            Image("Logo").resizable().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 5))
                            VStack(spacing: 0) {
                                Text("كآف AI").font(.headline).foregroundStyle(Theme.bone)
                                HStack(spacing: 4) {
                                    Circle().fill(isOnlineNow ? Theme.verdigris : Theme.amber).frame(width: 6, height: 6)
                                    Text(subtitle)
                                        .font(.caption2)
                                        .foregroundStyle(subtitleIsWarning ? Theme.copper : Theme.fog)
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
            .sheet(isPresented: $showModels) { ModelsView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showHistory) { HistoryView() }
            .onAppear { if models.installed.isEmpty && !settings.hasOnline { showModels = true } }
        }
    }

    private var messages: [Message] { store.current?.messages ?? [] }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if messages.isEmpty { EmptyState(onPick: { input = $0; focused = true }) }
                    ForEach(messages) { msg in
                        MessageBubble(message: msg,
                                      isStreaming: store.isGenerating && msg.id == messages.last?.id,
                                      status: msg.id == messages.last?.id ? store.status : nil,
                                      onRegenerate: msg.id == messages.last?.id && msg.role == "assistant" && !store.isGenerating
                                        ? { regenerate() } : nil)
                            .id(msg.id)
                    }
                    Color.clear.frame(height: 4).id("bottom")
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.text) { proxy.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: messages.count) { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: store.currentID) { proxy.scrollTo("bottom", anchor: .bottom) }
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button { imageMode.toggle() } label: {
                Image(systemName: imageMode ? "photo.fill" : "photo")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 42, height: 42)
                    .background(imageMode ? Theme.verdigris.opacity(0.25) : Theme.slate)
                    .foregroundStyle(imageMode ? Theme.verdigris : Theme.fog)
                    .clipShape(Circle())
            }
            .accessibilityLabel("وضع توليد الصور")

            TextField(imageMode ? "صف الصورة اللي تبغاها…" : "اكتب رسالتك…", text: $input, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .foregroundStyle(Theme.bone)
                .background(Theme.slate)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.line))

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
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .frame(width: 42, height: 42)
                        .background(canSend ? Theme.amber : Theme.line)
                        .foregroundStyle(Theme.graphite)
                        .clipShape(Circle())
                }
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.graphite)
        .overlay(Rectangle().fill(Theme.line).frame(height: 1), alignment: .top)
    }

    private var canSend: Bool { !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var isOnlineNow: Bool { store.useOnline(hasLocalModel: models.activeModel != nil) && network.isOnline }

    private var subtitle: String {
        let mode = settings.mode.title
        if store.useOnline(hasLocalModel: models.activeModel != nil) {
            return "\(mode) · أونلاين · \(settings.onlineModel)"
        }
        return "\(mode) · أوفلاين · \(models.activeModel?.name ?? "بدون نموذج")"
    }

    private var subtitleIsWarning: Bool {
        store.useOnline(hasLocalModel: models.activeModel != nil) ? !settings.hasOnline : models.activeModel == nil
    }

    private func send() {
        let model = models.activeModel
        let text = input
        input = ""
        store.send(text, model: model, modelPath: model.map { models.path(for: $0) }, imageMode: imageMode)
        imageMode = false
    }

    private func regenerate() {
        let model = models.activeModel
        store.regenerate(model: model, modelPath: model.map { models.path(for: $0) })
    }
}

private struct EmptyState: View {
    var onPick: (String) -> Void
    private let suggestions = [
        "اكتب لي تغريدة عن القهوة العربية",
        "اشرح لي الذكاء الاصطناعي ببساطة",
        "لخّص لي فوائد المشي اليومي",
        "ارسم فنجان قهوة عربية بجانب دلّة، بأسلوب فني",
    ]

    var body: some View {
        VStack(spacing: 18) {
            Image("Logo").resizable().frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.top, 50)
            Text("كآف AI").font(.title.bold()).foregroundStyle(Theme.bone)
            Text("مساعدك الذكي على جوالك — أونلاين أو بدون إنترنت، ويولّد الصور.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.fog)
                .padding(.horizontal, 30)
            VStack(spacing: 10) {
                ForEach(suggestions, id: \.self) { s in
                    Button { onPick(s) } label: {
                        Text(s)
                            .font(.callout)
                            .foregroundStyle(Theme.bone)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .cafCard()
                    }
                }
            }
            .padding(.top, 8)
        }
    }
}
