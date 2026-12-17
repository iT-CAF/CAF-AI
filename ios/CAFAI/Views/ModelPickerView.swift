import SwiftUI

/// Pick the chat model and the image model (local or any provider).
struct ModelPickerView: View {
    @EnvironmentObject var providers: ProviderStore
    @EnvironmentObject var models: ModelManager
    @Environment(\.dismiss) private var dismiss
    @State private var showProviders = false
    @State private var showLocal = false

    var body: some View {
        NavigationStack {
            List {
                Section("المحادثة — أونلاين") {
                    if providers.remoteChatModels.isEmpty {
                        Button { showProviders = true } label: {
                            Label("أضف مزوّدًا ومفتاح API", systemImage: "plus.circle")
                        }
                    }
                    ForEach(providers.remoteChatModels) { item in
                        let ref = item.ref
                        row(title: ProviderStore.shortName(item.model), subtitle: item.provider.name, icon: item.provider.icon,
                            selected: providers.chatModel == ref) { providers.chatModel = ref; dismiss() }
                    }
                }

                Section("المحادثة — على الجهاز (بدون إنترنت)") {
                    ForEach(models.installed) { m in
                        let ref = ModelRef(kind: .local, model: m.id)
                        row(title: m.name, subtitle: String(format: "%.1f GB · أوفلاين", m.sizeGB), icon: "iphone",
                            selected: providers.chatModel == ref) {
                            providers.chatModel = ref
                            models.activeModelID = m.id
                            dismiss()
                        }
                    }
                    Button { showLocal = true } label: { Label("تنزيل نماذج محلية", systemImage: "arrow.down.circle") }
                }

                Section("توليد الصور") {
                    ForEach(providers.remoteImageModels) { item in
                        let ref = item.ref
                        row(title: ProviderStore.shortName(item.model), subtitle: item.provider.name, icon: "photo",
                            selected: providers.imageModel == ref) { providers.imageModel = ref }
                    }
                    if OfflineImage.isSupported {
                        row(title: "Image Playground", subtitle: "على الجهاز · Apple Intelligence", icon: "apple.logo",
                            selected: providers.imageModel == .appleImage) { providers.imageModel = .appleImage }
                    }
                }

                Section {
                    Toggle("إذا انقطع الإنترنت استخدم النموذج المحلي", isOn: $providers.fallbackLocal)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.graphite)
            .navigationTitle("النماذج")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    Button { showProviders = true } label: { Image(systemName: "key") }
                }
            }
            .sheet(isPresented: $showProviders) { ProvidersView() }
            .sheet(isPresented: $showLocal) { ModelsView() }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func row(title: String, subtitle: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 26).foregroundStyle(selected ? Theme.amber : Theme.fog)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Theme.bone).lineLimit(1)
                    Text(subtitle).font(.caption2).foregroundStyle(Theme.fog)
                }
                Spacer()
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.amber) }
            }
        }
    }
}
