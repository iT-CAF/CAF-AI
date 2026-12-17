import SwiftUI

@main
struct CAFAIApp: App {
    @StateObject private var store = ChatStore()
    @StateObject private var models = ModelManager.shared
    @StateObject private var settings = AppSettings.shared
    @StateObject private var providers = ProviderStore.shared

    init() {
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = UIColor(Theme.graphite)
        nav.shadowColor = UIColor(Theme.line)
        nav.titleTextAttributes = [.foregroundColor: UIColor(Theme.bone)]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor(Theme.bone)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
    }

    var body: some Scene {
        WindowGroup {
            ChatView()
                .environmentObject(store)
                .environmentObject(models)
                .environmentObject(settings)
                .environmentObject(providers)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .preferredColorScheme(.dark)
                .tint(Theme.amber)
        }
    }
}
