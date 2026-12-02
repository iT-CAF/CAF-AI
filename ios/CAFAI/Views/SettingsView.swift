import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            Form {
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
                    }
                    Picker("ذاكرة المحادثة", selection: $settings.contextSize) {
                        Text("2K — أخف").tag(2048)
                        Text("4K — موصى به").tag(4096)
                        Text("8K — للأجهزة الحديثة").tag(8192)
                    }
                    Toggle("وضع التفكير (Qwen 3)", isOn: $settings.thinking)
                } header: {
                    Text("التوليد")
                } footer: {
                    Text("ذاكرة أكبر = يتذكر محادثات أطول لكن يستهلك ذاكرة أكثر.")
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
                    Text("برمجة وتصميم كآف · by CAF — يعمل بمحرك llama.cpp").font(.caption).foregroundStyle(Theme.fog)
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
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

struct HistoryView: View {
    @EnvironmentObject var store: ChatStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.conversations) { c in
                    Button { store.select(c.id); dismiss() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(c.title).lineLimit(1).foregroundStyle(c.id == store.currentID ? Theme.amber : Theme.bone)
                            Text(c.updated, style: .relative).font(.caption2).foregroundStyle(Theme.fog)
                        }
                    }
                }
                .onDelete { idx in store.delete(idx.map { store.conversations[$0].id }) }
            }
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
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
