import SwiftUI

struct ProvidersView: View {
    @EnvironmentObject var providers: ProviderStore
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Provider?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("اربط أكثر من خدمة، ولكل خدمة مفتاحها. تقدر تختار أي نموذج من أي خدمة لكل محادثة من أعلى الشاشة.")
                        .font(.footnote).foregroundStyle(Theme.fog)
                        .listRowBackground(Color.clear)
                }

                if !providers.providers.isEmpty {
                    Section("خدماتك") {
                        ForEach(providers.providers) { p in
                            Button { editing = p } label: { ProviderRow(provider: p) }
                        }
                        .onDelete { idx in idx.map { providers.providers[$0] }.forEach(providers.remove) }
                    }
                }

                Section("إضافة خدمة") {
                    ForEach(ProviderPresets.all(), id: \.name) { preset in
                        Button {
                            var p = preset
                            p.id = UUID()
                            providers.add(p)
                            editing = p
                        } label: {
                            Label(preset.name, systemImage: preset.icon).foregroundStyle(Theme.bone)
                        }
                    }
                }
            }
            .navigationTitle("المزوّدون ومفاتيح API")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } } }
            .sheet(item: $editing) { p in ProviderEditor(provider: p) }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

private struct ProviderRow: View {
    let provider: Provider

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: provider.icon)
                .frame(width: 34, height: 34)
                .background(Theme.line)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(Theme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name).foregroundStyle(Theme.bone)
                Text("\(provider.models.count) نموذج محادثة · \(provider.imageModels.count) صور")
                    .font(.caption2).foregroundStyle(Theme.fog)
            }
            Spacer()
            Image(systemName: provider.hasKey ? "key.fill" : "key")
                .foregroundStyle(provider.hasKey ? Theme.verdigris : Theme.copper)
        }
    }
}

struct ProviderEditor: View {
    @EnvironmentObject var providers: ProviderStore
    @Environment(\.dismiss) private var dismiss
    @State var provider: Provider
    @State private var key = ""
    @State private var newModel = ""
    @State private var newImageModel = ""
    @State private var fetched: [String] = []
    @State private var search = ""
    @State private var busy = false
    @State private var message: String?
    @State private var testImage: UIImage?
    @State private var imageBusy = false
    @State private var imageMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("الخدمة") {
                    TextField("الاسم", text: $provider.name)
                    LabeledContent("العنوان") {
                        TextField("https://…/v1", text: $provider.baseURL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    LabeledContent("مفتاح API") {
                        SecureField(provider.hasKey ? "محفوظ ••••" : "الصق المفتاح", text: $key)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    if let u = URL(string: provider.keyURL), !provider.keyURL.isEmpty {
                        Link("احصل على مفتاح من \(u.host ?? "الموقع")", destination: u)
                    }
                    Button {
                        Task { await testAndFetch() }
                    } label: {
                        HStack {
                            Text("حفظ واختبار وجلب النماذج")
                            if busy { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(busy)
                    if let message { Text(message).font(.caption).foregroundStyle(Theme.fog) }
                }

                Section {
                    ForEach(provider.models, id: \.self) { m in
                        HStack {
                            Text(m).font(.callout.monospaced()).environment(\.layoutDirection, .leftToRight)
                            Spacer()
                            if providers.chatModel == ModelRef(kind: .remote, providerID: provider.id, model: m) {
                                Image(systemName: "checkmark").foregroundStyle(Theme.amber)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { providers.chatModel = ModelRef(kind: .remote, providerID: provider.id, model: m) }
                    }
                    .onDelete { provider.models.remove(atOffsets: $0) }
                    HStack {
                        TextField("أضف اسم نموذج", text: $newModel)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .environment(\.layoutDirection, .leftToRight)
                        Button("إضافة") { addModel(newModel); newModel = "" }.disabled(newModel.isEmpty)
                    }
                } header: {
                    Text("نماذج المحادثة والرؤية")
                } footer: {
                    Text("اضغط على نموذج لجعله الافتراضي. نماذج الرؤية (VL / vision / 4o / gemini / kimi) تفهم الصور والفيديو.")
                }

                Section {
                    Picker("واجهة الصور", selection: $provider.imageAPI) {
                        Text("OpenAI").tag(ImageAPI.openAI)
                        Text("NVIDIA GenAI").tag(ImageAPI.nvidia)
                        Text("لا يدعم").tag(ImageAPI.none)
                    }
                    if provider.imageAPI != .none {
                        ForEach(provider.imageModels, id: \.self) { m in
                            HStack {
                                Text(m).font(.callout.monospaced()).environment(\.layoutDirection, .leftToRight)
                                Spacer()
                                if providers.imageModel == ModelRef(kind: .remote, providerID: provider.id, model: m) {
                                    Image(systemName: "checkmark").foregroundStyle(Theme.amber)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { providers.imageModel = ModelRef(kind: .remote, providerID: provider.id, model: m) }
                        }
                        .onDelete { provider.imageModels.remove(atOffsets: $0) }
                        HStack {
                            TextField("أضف نموذج صور", text: $newImageModel)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .environment(\.layoutDirection, .leftToRight)
                            Button("إضافة") {
                                let m = newImageModel.trimmingCharacters(in: .whitespaces)
                                if !m.isEmpty && !provider.imageModels.contains(m) { provider.imageModels.append(m) }
                                newImageModel = ""
                            }.disabled(newImageModel.isEmpty)
                        }
                    }
                    if provider.imageAPI != .none {
                        Button { Task { await testImageGeneration() } } label: {
                            HStack {
                                Label("اختبار توليد صورة", systemImage: "photo.badge.checkmark")
                                if imageBusy { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(imageBusy || provider.imageModels.isEmpty)
                        if let imageMessage {
                            Text(imageMessage).font(.caption).foregroundStyle(Theme.fog).textSelection(.enabled)
                        }
                        if let testImage {
                            Image(uiImage: testImage).resizable().scaledToFit()
                                .frame(maxHeight: 220)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                    }
                } header: {
                    Text("توليد الصور")
                } footer: {
                    Text("اضغط على نموذج لجعله الافتراضي. NVIDIA: الصق مفتاح nvapi- نفسه، والنماذج المجانية: flux.1-schnell (الأسرع) و flux.1-dev و flux-3-image-klein.")
                }

                if !fetched.isEmpty {
                    Section("كل نماذج الخدمة (\(fetched.count))") {
                        TextField("بحث…", text: $search)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        ForEach(filtered, id: \.self) { m in
                            Button { addModel(m) } label: {
                                HStack {
                                    Text(m).font(.caption.monospaced()).foregroundStyle(Theme.bone)
                                        .environment(\.layoutDirection, .leftToRight)
                                    Spacer()
                                    Image(systemName: provider.models.contains(m) ? "checkmark.circle.fill" : "plus.circle")
                                        .foregroundStyle(provider.models.contains(m) ? Theme.verdigris : Theme.amber)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(provider.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("حفظ") { save(); dismiss() } }
                ToolbarItem(placement: .cancellationAction) { Button("إغلاق") { dismiss() } }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private var filtered: [String] {
        let q = search.lowercased()
        let list = q.isEmpty ? fetched : fetched.filter { $0.lowercased().contains(q) }
        return Array(list.prefix(200))
    }

    private func addModel(_ name: String) {
        let m = name.trimmingCharacters(in: .whitespaces)
        guard !m.isEmpty, !provider.models.contains(m) else { return }
        provider.models.append(m)
    }

    private func save() {
        if !key.isEmpty { providers.setKey(key, for: provider) }
        providers.update(provider)
        if providers.chatModel == nil, provider.hasKey, let m = provider.models.first {
            providers.chatModel = ModelRef(kind: .remote, providerID: provider.id, model: m)
        }
        if providers.imageModel == nil, provider.hasKey, provider.imageAPI != .none, let m = provider.imageModels.first {
            providers.imageModel = ModelRef(kind: .remote, providerID: provider.id, model: m)
        }
    }

    private func testImageGeneration() async {
        save()
        guard let p = providers.provider(provider.id), p.hasKey else {
            imageMessage = "✗ أضف مفتاح API أولًا."; return
        }
        let ref = providers.imageModel
        let model = (ref?.providerID == p.id ? ref?.model : nil) ?? p.imageModels.first ?? ""
        imageBusy = true
        imageMessage = "جارٍ التوليد بـ \(model)…"
        testImage = nil
        defer { imageBusy = false }
        let started = Date()
        do {
            let data = try await OnlineClient.generateImage(provider: p, model: model,
                                                            prompt: "A cup of Arabic coffee next to a brass dallah, warm cinematic light")
            testImage = UIImage(data: data)
            imageMessage = String(format: "✓ نجح التوليد في %.1f ث", Date().timeIntervalSince(started))
        } catch {
            imageMessage = "✗ " + error.localizedDescription + "\nالتفاصيل في الإعدادات ← سجل المطوّر."
        }
    }

    private func testAndFetch() async {
        save()
        busy = true
        message = nil
        defer { busy = false }
        do {
            let list = try await providers.fetchModels(for: provider)
            fetched = list
            // Keep only curated models the service really offers (when it returned a list).
            if !list.isEmpty {
                let kept = provider.models.filter { list.contains($0) }
                provider.models = kept.isEmpty ? Array(list.prefix(5)) : kept
                providers.update(provider)
            }
            message = "✓ الاتصال ناجح — \(list.count) نموذج متاح. أضف ما تريد من القائمة بالأسفل."
        } catch {
            message = "✗ " + error.localizedDescription
        }
    }
}
