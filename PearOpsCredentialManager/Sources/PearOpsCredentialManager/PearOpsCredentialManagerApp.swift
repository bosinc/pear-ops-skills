import SwiftUI

@main
struct PearOpsCredentialManagerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Pear Ops Credential Manager") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 760, minHeight: 460)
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
