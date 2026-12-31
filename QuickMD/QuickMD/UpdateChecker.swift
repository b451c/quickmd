// GitHub / Homebrew build only: the Mac App Store version gets its updates
// from the App Store, and nothing of this file is compiled into it.
#if !APPSTORE
import Foundation

/// Asks GitHub for the number of the latest release, and says nothing about
/// the reader while it asks.
///
/// Why the headers are set here: left to itself, URLSession adds the user's
/// languages (Accept-Language) and the app's build and macOS's version
/// (User-Agent "QuickMD/38 CFNetwork/… Darwin/…"), measured 2026-12-31 on the
/// wire. The ephemeral session keeps no cookie and no cached answer, so two
/// checks cannot be linked and nothing of them stays on disk. PRIVACY.md
/// promises this; `UpdateCheckerTests` reads it off the wire.
enum UpdateChecker {
    static let releaseURL = URL(string: "https://api.github.com/repos/b451c/quickmd/releases/latest")!

    /// The latest release's version ("1.3.3"), nil when it could not be read.
    static func fetchLatestVersion(from url: URL = releaseURL) async -> String? {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("QuickMD", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        request.timeoutInterval = 10
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        // Strip leading "v" from tag (e.g. "v1.3.3" → "1.3.3")
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }
}
#endif
