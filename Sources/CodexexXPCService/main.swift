import Foundation

/// The helper keeps the ChatGPT sign-in in this folder, and a backup would hold a readable copy.
/// The whole folder is excluded, because every token renewal replaces the file in it.
func excludeSavedSignInFromBackups() {
    var folder = URL.applicationSupportDirectory.appending(path: "Codexex/Helper", directoryHint: .isDirectory)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try folder.setResourceValues(values)
    } catch {
        NSLog("Codexex could not exclude the saved sign-in from backups.")
    }
}

excludeSavedSignInFromBackups()

let delegate = CodexXPCServiceDelegate()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
