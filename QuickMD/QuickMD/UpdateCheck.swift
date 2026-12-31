// GitHub / Homebrew build only, like `UpdateChecker`: nothing of this file is
// compiled into the Mac App Store version.
#if !APPSTORE
import AppKit

/// The optional weekly check for a new version, and what is known of one. Off
/// until the reader says yes to the one question (`UpdateQuestionBar`, second
/// launch). A new version is a mark in the window and the Help item's title.
///
/// No timer: a check can start only when a document has been drawn (launch is
/// over) and when the app comes to the front. Nothing here wakes the Mac.
@MainActor
final class UpdateCheck: ObservableObject {
    /// All that is stored, in the app's own settings.
    enum Keys {
        static let weekly = "updateCheck.weekly"                    // Bool, the answer; absent = never asked
        static let hasRunBefore = "updateCheck.hasRunBefore"        // Bool, an earlier launch showed a document
        static let lastCheck = "updateCheck.lastCheck"              // Date
        static let lastCheckFailed = "updateCheck.lastCheckFailed"  // Bool
        static let latestVersion = "updateCheck.latestVersion"      // String, as GitHub last named it
        static let hiddenVersion = "updateCheck.hiddenVersion"      // String, its mark was put away
    }

    static let shared = UpdateCheck(
        defaults: .standard,
        currentVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
        now: Date.init, fetch: { await UpdateChecker.fetchLatestVersion() })

    let currentVersion: String
    @Published private(set) var isAsking = false
    @Published private(set) var isWeekly: Bool
    /// The latest version, when it is newer than this one.
    @Published private(set) var newVersion: String?
    @Published private var hiddenVersion: String?
    /// The version the windows' mark names; none once it was put away.
    var markedVersion: String? { newVersion == hiddenVersion ? nil : newVersion }

    /// The weekly check that is running.
    private(set) var running: Task<Void, Never>?
    private var isLaunchOver = false
    /// The open windows whose document was drawn.
    private var windows: Set<UUID> = []
    private let defaults: UserDefaults
    private let now: () -> Date
    private let fetch: () async -> String?

    /// Reads three settings and starts nothing: the Help menu makes the
    /// shared instance while the app launches.
    init(defaults: UserDefaults, currentVersion: String, now: @escaping () -> Date, fetch: @escaping () async -> String?) {
        self.defaults = defaults
        self.currentVersion = currentVersion
        self.now = now
        self.fetch = fetch
        isWeekly = defaults.bool(forKey: Keys.weekly)
        hiddenVersion = defaults.string(forKey: Keys.hiddenVersion)
        if isWeekly { newVersion = Self.newer(defaults.string(forKey: Keys.latestVersion), than: currentVersion) }
    }

    /// A document is on screen; the first one ends the launch.
    func documentDrawn(in window: UUID) {
        windows.insert(window)
        if !isLaunchOver {
            isLaunchOver = true
            isAsking = defaults.bool(forKey: Keys.hasRunBefore) && defaults.object(forKey: Keys.weekly) == nil
            defaults.set(true, forKey: Keys.hasRunBefore)
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.checkIfDue() }
            }
        }
        checkIfDue()
    }

    /// The bar is in front of the reader. The answer is no from here until
    /// they say yes: close the bar, the window or the app, it never asks again.
    func questionShown() {
        if isAsking { defaults.set(false, forKey: Keys.weekly) }
    }

    /// The last window closed under a question that was up: that was the
    /// answer, and the next document of this launch does not bring it back.
    func documentClosed(in window: UUID) {
        windows.remove(window)
        if windows.isEmpty, defaults.object(forKey: Keys.weekly) != nil { isAsking = false }
    }

    /// The answer in the bar, or the switch in Settings (an answer too).
    func setWeekly(_ weekly: Bool) {
        isAsking = false
        isWeekly = weekly
        defaults.set(weekly, forKey: Keys.weekly)
        // A version found by hand in an earlier launch, now that it is wanted.
        if weekly { newVersion = Self.newer(defaults.string(forKey: Keys.latestVersion), than: currentVersion) }
        checkIfDue()
    }

    private func checkIfDue() {
        guard isWeekly, running == nil, isDue else { return }
        // Written before the request: a check cut short by a quit is a failed
        // one, never asked again at every launch.
        defaults.set(now(), forKey: Keys.lastCheck)
        defaults.set(true, forKey: Keys.lastCheckFailed)
        running = Task {
            _ = await checkNow()
            running = nil
        }
    }

    /// Seven days after a check, one after a failed one. A date in the future
    /// (the clock was set back) counts as none: it would stop the checks.
    private var isDue: Bool {
        guard let last = defaults.object(forKey: Keys.lastCheck) as? Date, last <= now() else { return true }
        return now().timeIntervalSince(last) >= (defaults.bool(forKey: Keys.lastCheckFailed) ? 1 : 7) * 86_400
    }

    /// Asks GitHub now (also Help ▸ Check for Updates…); false = no answer.
    func checkNow() async -> Bool {
        guard let version = await fetch() else { return false }
        defaults.set(now(), forKey: Keys.lastCheck)
        defaults.set(false, forKey: Keys.lastCheckFailed)
        defaults.set(version, forKey: Keys.latestVersion)
        newVersion = Self.newer(version, than: currentVersion)
        return true
    }

    /// Puts the mark away until the next version; Help still names this one.
    func hideMark() {
        hiddenVersion = newVersion
        defaults.set(newVersion, forKey: Keys.hiddenVersion)
    }

    /// `version` when it is above `current`, number by number ("1.10" is above
    /// "1.9", "1.19.0" is "1.19"). A tag that is no number, or has more than
    /// four of them, is never offered.
    static func newer(_ version: String?, than current: String) -> String? {
        func numbers(_ text: String) -> [Int]? {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
            return parts.count > 4 || parts.contains { $0 < 0 } ? nil : parts + Array(repeating: 0, count: 4 - parts.count)
        }
        guard let version, let new = numbers(version), let old = numbers(current) else { return nil }
        return old.lexicographicallyPrecedes(new) ? version : nil
    }
}

/// Whether this copy of the app is Homebrew's. The app carries no trace of it;
/// Homebrew's records do: `<prefix>/Caskroom/quickmd/<version>/QuickMD.app` is
/// a link to where the cask put the app (`Cask::Artifact::Moved#post_move`).
/// It must lead to THIS copy: a downloaded one beside it gets the download page,
/// as does a Homebrew with a prefix of its own.
enum HomebrewInstall {
    /// The full name: Homebrew 7 refuses the short one of an untrusted tap.
    static let upgradeCommand = "brew upgrade --cask b451c/quickmd/quickmd"

    static func contains(_ app: URL, caskrooms: [String] = ["/opt/homebrew/Caskroom", "/usr/local/Caskroom"]) -> Bool {
        let path = app.resolvingSymlinksInPath().path
        return caskrooms.map { URL(fileURLWithPath: $0).appendingPathComponent("quickmd") }.contains { cask in
            let versions = try? FileManager.default.contentsOfDirectory(at: cask, includingPropertiesForKeys: nil)
            return versions?.contains { $0.appendingPathComponent("QuickMD.app").resolvingSymlinksInPath().path == path } ?? false
        }
    }
}
#endif
