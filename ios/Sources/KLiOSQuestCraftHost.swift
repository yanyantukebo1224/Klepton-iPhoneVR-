import Foundation
import Combine

/// iOS-owned storage and download boundary for the QuestCraft/Pojlib port.
/// This deliberately contains no Android Context, Activity, or dlopen calls.
@MainActor
final class KLiOSQuestCraftHost: ObservableObject {
    static let shared = KLiOSQuestCraftHost()

    @Published private(set) var status = "Not prepared"

    private init() {}

    var rootURL: URL {
        URL(fileURLWithPath: KLiOSQuestCraftRootPath(), isDirectory: true)
    }

    @discardableResult
    func prepare() throws -> URL {
        let result = KLiOSQuestCraftPrepare()
        guard result == 0 else {
            status = "Storage setup failed (\(result))"
            throw NSError(domain: "KLiOSQuestCraftHost", code: Int(result),
                          userInfo: [NSLocalizedDescriptionKey: "Could not prepare QuestCraft storage"])
        }
        status = "Storage ready"
        return rootURL
    }

    func url(for relativePath: String) throws -> URL {
        guard let path = KLiOSQuestCraftResolvePath(relativePath) else {
            throw NSError(domain: "KLiOSQuestCraftHost", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "Invalid QuestCraft relative path"])
        }
        return URL(fileURLWithPath: path)
    }

    /// Downloads user-requested Minecraft metadata/assets into the app container.
    /// The caller owns URL allow-listing and any required account authorization.
    func download(from remoteURL: URL, to relativePath: String) async throws -> URL {
        let destination = try url(for: relativePath)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let (temporaryURL, response) = try await URLSession.shared.download(from: remoteURL)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "KLiOSQuestCraftHost", code: http.statusCode,
                          userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)"])
        }
        let fm = FileManager.default
        let staged = destination.appendingPathExtension("download")
        try? fm.removeItem(at: staged)
        try fm.moveItem(at: temporaryURL, to: staged)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: staged, to: destination)
        status = "Downloaded \(destination.lastPathComponent)"
        return destination
    }

    func log(_ message: String) {
        KLiOSQuestCraftLog(message)
        status = message
    }
}
