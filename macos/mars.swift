import AppKit
import Darwin
import Foundation
import SwiftUI
import Security
import LocalAuthentication
import Network
import CryptoKit
import UniformTypeIdentifiers

private struct MarsWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "workspace") }.keyboardShortcut("n", modifiers: [.command, .shift])
        }
    }
}

#if !MARS_RUNNER_TEST && !MARS_KEYCHAIN_TEST
@main
struct MarsApp: App {
    @StateObject private var runner = Runner()
    init() {
        signal(SIGPIPE, SIG_IGN)
        #if !MARS_UI_TEST
        ModelRoute.cleanSelections(.standard)
        #endif
    }
    var body: some Scene {
        WindowGroup(id: "workspace") {
            if let folder = try? Self.directory() {
                AccountGate { Workspace(home: folder) }
                    .onReceive(NSWorkspace.shared.notificationCenter.publisher(
                        for: NSWorkspace.willSleepNotification)) { _ in
                        VaultKey.lock()
                    }
                    .onReceive(NSWorkspace.shared.notificationCenter.publisher(
                        for: NSWorkspace.screensDidSleepNotification)) { _ in
                        VaultKey.lock()
                    }
            } else { Text("Cannot open Mars data directory.") }
        }
        .defaultSize(width: 1280, height: 840)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands { MarsWindowCommands() }
        Settings {
            if let folder = try? Self.directory() {
                SettingsView(runner: runner, home: folder)
            } else { Text("Cannot open Mars data directory.") }
        }
    }
    static func directory() throws -> URL {
        let fm = FileManager.default
        #if MARS_UI_TEST
        // Disposable profile for UI automation; never compiled into the shipped app.
        let arguments = CommandLine.arguments
        var override = ProcessInfo.processInfo.environment["MARS_DATA_DIR"]
        if let index = arguments.firstIndex(of: "--ui-test-data"), index + 1 < arguments.count {
            override = arguments[index + 1]
        }
        if let override {
            try fm.createDirectory(atPath: override, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return URL(fileURLWithPath: override)
        }
        #endif
        let folder = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true).appendingPathComponent("MarsDevelopment")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
}
#endif
