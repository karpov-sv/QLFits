import Foundation

/// Makes macOS forget the thumbnails it has, and which extension it took them from.
enum IconCache {
    private static let commands = [
        // Remembers the extension for each file type, and ignores polite requests to quit
        ["/usr/bin/killall", "-9", "com.apple.quicklook.ThumbnailsAgent"],
        ["/usr/bin/qlmanage", "-r", "cache"],
        ["/usr/bin/qlmanage", "-r"],
        ["/usr/bin/killall", "Finder"],
    ]

    static func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            for command in commands {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: command[0])
                process.arguments = Array(command.dropFirst())
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                // A failed step, like an agent that was not running, does not matter for the others
                if (try? process.run()) != nil { process.waitUntilExit() }
            }
        }
    }
}
