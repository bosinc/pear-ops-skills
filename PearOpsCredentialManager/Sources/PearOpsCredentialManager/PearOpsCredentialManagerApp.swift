import SwiftUI

@main
struct PearOpsCredentialManagerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Pear Ops Credential Manager") {
            TabView {
                ContentView()
                    .tabItem { Label("Credentials", systemImage: "key.fill") }
                SkillsView()
                    .tabItem { Label("Skills", systemImage: "square.stack.3d.up.fill") }
            }
            .environmentObject(model)
            .frame(minWidth: 860, minHeight: 560)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Credential") { model.showingNewCredential = true }
                    .keyboardShortcut("n", modifiers: [.command])
            }
        }
    }
}
