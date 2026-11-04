import SwiftUI

@main
struct MadobeApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .defaultSize(width: 1_200, height: 800)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
