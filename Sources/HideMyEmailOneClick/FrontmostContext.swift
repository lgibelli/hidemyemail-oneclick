// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import OneClickCore

/// Picks a label for a new address from what the user is looking at: the
/// website in the front browser tab, else the front app's name.
enum FrontmostContext {
    /// Browsers whose scripting dictionary exposes the front tab's URL.
    private static let tabURLScripts: [String: String] = {
        let safari = "URL of current tab of front window"
        let chromium = "URL of active tab of front window"
        return [
            "com.apple.Safari": safari,
            "com.apple.SafariTechnologyPreview": safari,
            "com.google.Chrome": chromium,
            "com.google.Chrome.beta": chromium,
            "com.brave.Browser": chromium,
            "com.microsoft.edgemac": chromium,
            "com.vivaldi.Vivaldi": chromium,
            "company.thebrowser.Browser": chromium,  // Arc
            "com.operasoftware.Opera": chromium,
        ]
    }()

    private static let ignoredApps: Set<String> = [
        "com.apple.finder", "com.apple.loginwindow", Bundle.main.bundleIdentifier ?? "",
    ]

    static func label(for app: NSRunningApplication?, useBrowserTab: Bool) async -> String {
        guard let app, let bundleID = app.bundleIdentifier else { return Labels.fallback() }

        if useBrowserTab, let property = tabURLScripts[bundleID] {
            // The first time, macOS asks whether this app may read the browser's tabs.
            let script = "tell application id \"\(bundleID)\" to return \(property)"
            if let url = await runAppleScript(script), let label = Labels.label(forPage: url) {
                return label
            }
        }
        if !ignoredApps.contains(bundleID), let name = app.localizedName, !name.isEmpty {
            return name
        }
        return Labels.fallback()
    }

    /// Runs a one-line AppleScript with osascript, off the main thread. Gives up
    /// after `timeout` seconds (long enough to answer macOS's permission prompt).
    private static func runAppleScript(_ source: String, timeout: TimeInterval = 20) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", source]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in done.signal() }
                do { try process.run() } catch {
                    continuation.resume(returning: nil)
                    return
                }
                if done.wait(timeout: .now() + timeout) == .timedOut {
                    process.terminate()
                    continuation.resume(returning: nil)
                    return
                }
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: process.terminationStatus == 0 ? text : nil)
            }
        }
    }
}
