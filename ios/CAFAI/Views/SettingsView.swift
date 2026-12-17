import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: ChatStore
    @EnvironmentObject var providers: ProviderStore
    @EnvironmentObject var models: ModelManager
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    @State private var showProviders = false
    @State private var showLocal = false
    @State private var showPicker = false

    var body: some View {
        NavigationStack {
            Form {
                Section("الخدمات والنماذج") {
                    Button { showProviders = true } label: {
                        row("key.fill", "المزوّدون ومفاتيح API", "\(providers.providers.filter(\.hasKey).count) مفعّل")
                    }
                    Button { showPicker = true } label: {
                        row("bubble.left.and.text.bubble.right", "نموذج المحادثة", providers.displayName(providers.chatModel))
                    }
                    Button { showPicker = true } label: {
                        row("wand.and.stars", "نموذج الصور", providers.imageModel.map { providers.displayName($0) } ?? "تلقائي")
                    }
                    Button { showLocal = true } label: {
                        row("iphone", "النماذج المحلية (بدون إنترنت)", "\(models.installed.count) مثبّت")
                    }
                    Toggle("الرجوع للنموذج المحلي عند انقطاع الإنترنت", isOn: $providers.fallbackLocal)
                }

                Section("شخصية المساعد") {
                    TextEditor(text: $settings.systemPrompt)
                        .frame(minHeight: 120)
                    Button("استعادة الافتراضي") { settings.systemPrompt = AppSettings.defaultPrompt }
                }

                Section {
                    VStack(alignment: .leading) {
                        Text("الإبداع: \(String(format: "%.1f", settings.temperature))")
                        Slider(value: $settings.temperature, in: 0...1.5, step: 0.1)
                    }
                    Picker("طول الرد الأقصى", selection: $settings.maxTokens) {
                        Text("قصير (512)").tag(512)
                        Text("متوسط (1024)").tag(1024)
                        Text("طويل (2048)").tag(2048)
                        Text("طويل جدًا (8192)").tag(8192)
                    }
                    Picker("ذاكرة النموذج المحلي", selection: $settings.contextSize) {
                        Text("2K — أخف").tag(2048)
                        Text("4K — موصى به").tag(4096)
                        Text("8K — للأجهزة الحديثة").tag(8192)
                    }
                    Toggle("وضع التفكير (Qwen 3 المحلي)", isOn: $settings.thinking)
                    Toggle("اهتزاز خفيف عند انتهاء الرد", isOn: $settings.haptics)
                } header: {
                    Text("التوليد")
                }

                Section {
                    Label(OfflineImage.isSupported ? "مدعوم في هذا النظام (يحتاج Apple Intelligence)" : "يحتاج iOS 18.4 أو أحدث",
                          systemImage: OfflineImage.isSupported ? "checkmark.seal" : "xmark.seal")
                        .foregroundStyle(OfflineImage.isSupported ? Theme.verdigris : Theme.copper)
                } header: {
                    Text("توليد الصور بدون إنترنت")
                } footer: {
                    Text("اضغط + ثم «توليد صورة»، أو ابدأ رسالتك بـ «ارسم».")
                }

                Section {
                    Button("حذف كل المحادثات", role: .destructive) { confirmClear = true }
                }

                Section {
                    HStack {
                        Image("Logo").resizable().frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 9))
                        VStack(alignment: .leading) {
                            Text("كآف AI للآيفون").font(.headline)
                            Text("الإصدار \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                                .font(.caption).foregroundStyle(Theme.fog)
                        }
                    }
                    Link("it-caf.com", destination: URL(string: "https://it-caf.com")!)
                    Text("برمجة وتصميم كآف · by CAF").font(.caption).foregroundStyle(Theme.fog)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.graphite)
            .navigationTitle("الإعدادات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } } }
            .confirmationDialog("حذف كل المحادثات؟", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("حذف", role: .destructive) { store.clearAll() }
            }
            .sheet(isPresented: $showProviders) { ProvidersView() }
            .sheet(isPresented: $showLocal) { ModelsView() }
            .sheet(isPresented: $showPicker) { ModelPickerView() }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func row(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack {
            Image(systemName: icon).foregroundStyle(Theme.amber).frame(width: 24)
            Text(title).foregroundStyle(Theme.bone)
            Spacer()
            Text(value).font(.caption).foregroundStyle(Theme.fog).lineLimit(1)
            Image(systemName: "chevron.left").font(.caption2).foregroundStyle(Theme.fog)
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var renaming: Conversation?
    @State private var newTitle = ""

    private var filtered: [Conversation] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.conversations }
        return store.conversations.filter { c in
            c.title.localizedCaseInsensitiveContains(q) || c.messages.contains { $0.text.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(filtered) { c in
                    Button { store.select(c.id); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(c.title).lineLimit(1).foregroundStyle(c.id == store.currentID ? Theme.amber : Theme.bone)
                            HStack(spacing: 6) {
                                Text(c.updated, style: .relative)
                                Text("· \(c.messages.count) رسالة")
                            }
                            .font(.caption2).foregroundStyle(Theme.fog)
                        }
                    }
                    .contextMenu {
                        Button { newTitle = c.title; renaming = c } label: { Label("إعادة تسمية", systemImage: "pencil") }
                        ShareLink(item: c.markdown) { Label("تصدير", systemImage: "square.and.arrow.up") }
                        Button(role: .destructive) { store.delete([c.id]) } label: { Label("حذف", systemImage: "trash") }
                    }
                }
                .onDelete { idx in store.delete(idx.map { filtered[$0].id }) }
            }
            .searchable(text: $search, prompt: "ابحث في المحادثات")
            .scrollContentBackground(.hidden)
            .background(Theme.graphite)
            .navigationTitle("المحادثات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) {
                    Button { store.newConversation(); dismiss() } label: { Image(systemName: "square.and.pencil") }
                        .disabled(store.isGenerating)
                }
            }
            .alert("إعادة تسمية", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("العنوان", text: $newTitle)
                Button("حفظ") { if let c = renaming { store.rename(c.id, to: newTitle) } }
                Button("إلغاء", role: .cancel) {}
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
