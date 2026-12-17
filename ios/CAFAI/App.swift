import SwiftUI

@main
struct CAFAIApp: App {
    @StateObject private var store = ChatStore()
    @StateObject private var models = ModelManager.shared
    @StateObject private var settings = AppSettings.shared
    @StateObject private var providers = ProviderStore.shared
    @AppStorage("appearance") private var appearance = 0   // 0 system · 1 light · 2 dark

    var body: some Scene {
        WindowGroup {
            ChatView()
                .environmentObject(store)
                .environmentObject(models)
                .environmentObject(settings)
                .environmentObject(providers)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .preferredColorScheme(appearance == 1 ? .light : appearance == 2 ? .dark : nil)
                .tint(Theme.amber)
        }
    }
}
