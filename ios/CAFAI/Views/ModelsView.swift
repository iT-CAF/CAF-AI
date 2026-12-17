import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @EnvironmentObject var models: ModelManager
    @Environment(\.dismiss) private var dismiss
    @State private var importing = false
    @State private var customURL = ""
    @State private var confirmDelete: ModelInfo?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("النماذج تعمل على جوالك مباشرة بدون إنترنت. نزّل نموذجًا مرة واحدة (يحتاج اتصالًا وقت التنزيل فقط)، ثم اختره للمحادثة.")
                        .font(.footnote)
                        .foregroundStyle(Theme.fog)
                        .listRowBackground(Color.clear)
                }

                if !models.installed.isEmpty {
                    Section("على جهازك") {
                        ForEach(models.installed) { m in
                            Button { models.activeModelID = m.id; dismiss() } label: {
                                HStack {
                                    Image(systemName: models.activeModel?.id == m.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(models.activeModel?.id == m.id ? Theme.amber : Theme.fog)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.name).foregroundStyle(Theme.bone)
                                        Text(String(format: "%.1f GB", m.sizeGB)).font(.caption).foregroundStyle(Theme.fog)
                                    }
                                    Spacer()
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) { confirmDelete = m } label: { Label("حذف", systemImage: "trash") }
                            }
                        }
                    }
                }

                Section("متجر النماذج") {
                    ForEach(ModelCatalog.models.filter { !models.isInstalled($0) }) { m in
                        CatalogRow(model: m)
                    }
                }

                Section {
                    Button { importing = true } label: {
                        Label("استيراد ملف ‎.gguf من «الملفات»", systemImage: "square.and.arrow.down")
                    }
                    HStack {
                        TextField("أو الصق رابط ‎.gguf (Hugging Face)", text: $customURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .environment(\.layoutDirection, .leftToRight)
                        Button("تنزيل") { models.download(customURL: customURL); customURL = "" }
                            .disabled(customURL.isEmpty)
                    }
                } header: {
                    Text("نموذج آخر")
                } footer: {
                    Text("يمكنك أيضًا نسخ ملفات ‎.gguf إلى مجلد «كآف AI ← Models» من تطبيق الملفات.")
                }

                if let err = models.lastError {
                    Section { Text(err).foregroundStyle(Theme.copper).font(.footnote) }
                }
            }
            .navigationTitle("النماذج")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("تم") { dismiss() } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data]) { result in
                if case .success(let url) = result { models.importFile(from: url) }
            }
            .alert("حذف النموذج؟", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
                Button("حذف", role: .destructive) { if let m = confirmDelete { models.delete(m) } }
                Button("إلغاء", role: .cancel) {}
            } message: {
                Text(confirmDelete?.name ?? "")
            }
            .onAppear { models.refresh() }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

private struct CatalogRow: View {
    @EnvironmentObject var models: ModelManager
    let model: ModelInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.name).font(.body.weight(.semibold)).foregroundStyle(Theme.bone)
                Spacer()
                if models.isDownloading(model) {
                    Button { models.cancel(model) } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(Theme.fog)
                        .buttonStyle(.borderless)
                } else {
                    Button { models.download(model) } label: {
                        Label(String(format: "%.1f GB", model.sizeGB), systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                }
            }
            Text(model.note).font(.caption).foregroundStyle(Theme.fog)
            HStack(spacing: 10) {
                Text("العربية: " + String(repeating: "★", count: model.arabic) + String(repeating: "☆", count: 5 - model.arabic))
                Text("الذاكرة ≈ \(String(format: "%.1f", model.ramGB)) GB")
                Spacer()
                let fit = HardwareFit.check(ramGB: model.ramGB)
                Label(fit.title, systemImage: fit.icon)
                    .foregroundStyle(fit.color)
            }
            .font(.caption2)
            .foregroundStyle(Theme.verdigris)
            if let p = models.progress[model.id] {
                ProgressView(value: p)
                Text("\(Int(p * 100))٪ — أبقِ التطبيق مفتوحًا حتى يكتمل التنزيل").font(.caption2).foregroundStyle(Theme.fog)
            }
        }
        .padding(.vertical, 4)
    }
}


/// LM Studio-style "will it run on my device" estimate.
enum HardwareFit {
    case great, ok, tight

    static var deviceRAM: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    static func check(ramGB: Double) -> HardwareFit {
        // iOS lets an app use roughly half of physical memory.
        let budget = deviceRAM * 0.5
        if ramGB <= budget * 0.6 { return .great }
        if ramGB <= budget { return .ok }
        return .tight
    }

    var title: String {
        switch self {
        case .great: return "مناسب لجهازك"
        case .ok: return "يعمل بحدود"
        case .tight: return "ثقيل على جهازك"
        }
    }
    var icon: String {
        switch self {
        case .great: return "checkmark.circle.fill"
        case .ok: return "exclamationmark.circle.fill"
        case .tight: return "xmark.circle.fill"
        }
    }
    var color: Color {
        switch self {
        case .great: return Theme.verdigris
        case .ok: return Theme.amber
        case .tight: return Theme.copper
        }
    }
}
