import SwiftUI

@main
struct EnglishAssistantApp: App {
    @State private var settings: SettingsStore
    @State private var catalog: ModelCatalog
    @State private var session: SessionController

    init() {
        let settings = SettingsStore()
        let catalog = ModelCatalog()
        _settings = State(initialValue: settings)
        _catalog = State(initialValue: catalog)
        let session = SessionController(settings: settings, catalog: catalog)
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-demo") || arguments.contains("-demoHelp") {
            session.loadDemo(help: arguments.contains("-demoHelp"))
        }
        #endif
        _session = State(initialValue: session)
    }

    var body: some Scene {
        WindowGroup {
            LiveView()
                .environment(settings)
                .environment(catalog)
                .environment(session)
                .task { await catalog.load() }
        }
    }
}
