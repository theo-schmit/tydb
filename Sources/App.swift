import SwiftUI

@main
struct tyDBApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 48))
            Text("tyDB").font(.largeTitle.bold())
            Text("built by estudio").foregroundStyle(.secondary)
        }
    }
}
