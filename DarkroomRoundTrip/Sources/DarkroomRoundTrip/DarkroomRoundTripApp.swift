import AppKit
import DarkroomCore
import SwiftUI

@main
struct DarkroomRoundTripApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = DarkroomViewModel.live()

    var body: some Scene {
        WindowGroup("Darkroom Round-Trip") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1100, minHeight: 680)
        }
    }
}

/// `swift run` starts a plain executable; make it a regular foreground app with a Dock icon.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
