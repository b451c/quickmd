#if !APPSTORE
import AppKit
import XCTest

/// The optional weekly check for a new version (`UpdateCheck`): asked once,
/// off without a yes, at most one request in seven days, silent when it
/// fails. The clock is a value the test moves; every request is counted by
/// the injected fetch, so nothing here touches the network.
@MainActor
final class UpdateCheckTests: XCTestCase {

    private var suite: TemporaryDefaults!
    private var now = Date(timeIntervalSince1970: 1_798_700_000)
    private var requests = 0
    /// What GitHub answers; nil = no answer.
    private var answer: String? = "1.19"
    private let day: TimeInterval = 86_400
    private let window = UUID()

    override func setUp() async throws {
        suite = try TemporaryDefaults("UpdateCheckTests")
    }

    override func tearDown() async throws {
        suite.remove()
        suite = nil
    }

    /// One launch of the app: a new instance over the same settings.
    private func launch(version: String = "1.19", showsDocument: Bool = true) async -> UpdateCheck {
        let check = UpdateCheck(defaults: suite.defaults, currentVersion: version, now: { [unowned self] in self.now },
                                fetch: { [unowned self] in self.requests += 1; return self.answer })
        if showsDocument { check.documentDrawn(in: window) }
        await check.running?.value
        return check
    }

    /// The app comes to the front; ends when a check it may have started has.
    private func activate(_ check: UpdateCheck) async {
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        // The observer's own main-actor task was queued before this one.
        await Task { @MainActor in }.value
        await check.running?.value
    }

    // MARK: - The question

    func testTheQuestionComesAtTheSecondLaunchAndNeverAgain() async {
        let first = await launch()
        XCTAssertFalse(first.isAsking, "not at the first launch")
        first.documentDrawn(in: window)
        XCTAssertFalse(first.isAsking, "nor with a second document in it")

        let second = await launch()
        XCTAssertTrue(second.isAsking)
        second.questionShown()
        XCTAssertTrue(second.isAsking, "the bar stays until it is answered or closed")

        // No answer: the window was closed, the app quit.
        let third = await launch()
        XCTAssertFalse(third.isAsking)
        XCTAssertFalse(third.isWeekly, "no answer is a no")
        XCTAssertEqual(requests, 0)
    }

    /// Closing the window is an answer too: the next document of the same
    /// launch does not ask again. Another window that is still open keeps it.
    func testAWindowClosedUnderTheQuestionEndsIt() async {
        _ = await launch()
        let check = await launch()
        let other = UUID()
        check.documentDrawn(in: other)
        check.questionShown()
        check.documentClosed(in: other)
        XCTAssertTrue(check.isAsking, "still up in the other window")
        check.documentClosed(in: window)
        XCTAssertFalse(check.isAsking)
        check.documentDrawn(in: UUID())
        XCTAssertFalse(check.isAsking, "asked once")
        XCTAssertFalse(check.isWeekly)
    }

    /// A window closed before its bar came up (Reading Mode) answered nothing.
    func testAWindowClosedBeforeTheQuestionShowedKeepsIt() async {
        _ = await launch()
        let check = await launch()
        check.documentClosed(in: window)
        XCTAssertTrue(check.isAsking)
    }

    /// The bar waits while Source Edit shows; a launch in which it never came
    /// up has not used the question up.
    func testAQuestionNobodySawIsAskedAtTheNextLaunch() async {
        _ = await launch()
        _ = await launch()
        let third = await launch()
        XCTAssertTrue(third.isAsking)
    }

    func testALaunchWithoutADocumentDoesNotCount() async {
        _ = await launch(showsDocument: false)
        let second = await launch()
        XCTAssertFalse(second.isAsking)
    }

    func testTheAnswersHold() async {
        for yes in [true, false] {
            suite.defaults.removeObject(forKey: UpdateCheck.Keys.weekly)
            _ = await launch()
            let asked = await launch()
            asked.questionShown()
            asked.setWeekly(yes)
            XCTAssertFalse(asked.isAsking)
            await asked.running?.value
            let next = await launch()
            XCTAssertFalse(next.isAsking)
            XCTAssertEqual(next.isWeekly, yes)
        }
        XCTAssertEqual(requests, 1, "yes checks at once, no never")
    }

    /// The switch in Settings answers the question before it is asked, and
    /// ends one that is up.
    func testTheSwitchInSettingsIsAnAnswer() async {
        let first = await launch()
        first.setWeekly(true)
        first.setWeekly(false)
        await first.running?.value
        let second = await launch()
        XCTAssertFalse(second.isAsking)

        suite.defaults.removeObject(forKey: UpdateCheck.Keys.weekly)
        let asking = await launch()
        XCTAssertTrue(asking.isAsking)
        asking.setWeekly(true)
        XCTAssertFalse(asking.isAsking)
        await asking.running?.value
    }

    // MARK: - The schedule

    func testOffMeansNoRequestEver() async {
        let check = await launch()
        now += 400 * day
        await activate(check)
        _ = await launch()
        XCTAssertEqual(requests, 0)
    }

    func testAtMostOneRequestInSevenDays() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        let check = await launch()
        XCTAssertEqual(requests, 1)
        // Two launches, two documents and the app brought forward, all week.
        for _ in 0..<6 {
            now += day
            await activate(check)
            check.documentDrawn(in: window)
            _ = await launch()
        }
        now += day - 1
        await activate(check)
        XCTAssertEqual(requests, 1, "not a second before the seven days are over")
        now += 1
        await activate(check)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(suite.defaults.object(forKey: UpdateCheck.Keys.lastCheck) as? Date, now)
    }

    func testAFailedCheckIsTriedAgainTheNextDay() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        answer = nil
        let check = await launch()
        XCTAssertEqual(requests, 1)
        XCTAssertNil(check.newVersion)
        for _ in 0..<5 { await activate(check) }
        now += day - 1
        await activate(check)
        _ = await launch()
        XCTAssertEqual(requests, 1, "never in a loop, also not by relaunching")
        now += 1
        answer = "1.20"
        await activate(check)
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(check.newVersion, "1.20")
        now += 6 * day
        await activate(check)
        XCTAssertEqual(requests, 2, "after an answer the week counts again")
    }

    /// The date is written before the request goes out: a check that never
    /// ended (the app quit) is not repeated by the next launch the same day.
    func testACheckCutShortCountsAsAFailedOne() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        var release: CheckedContinuation<Void, Never>?
        let started = expectation(description: "the request is out")
        let check = UpdateCheck(defaults: suite.defaults, currentVersion: "1.19", now: { [unowned self] in self.now },
                                fetch: {
            await withCheckedContinuation { release = $0; started.fulfill() }
            return nil
        })
        check.documentDrawn(in: window)
        await fulfillment(of: [started], timeout: 30)
        _ = await launch()
        XCTAssertEqual(requests, 0)
        now += day
        _ = await launch()
        XCTAssertEqual(requests, 1)
        release?.resume()
        await check.running?.value
    }

    /// A clock that was ahead once must not stop the checks until that day.
    func testADateInTheFutureDoesNotStopTheChecks() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        suite.defaults.set(now + 300 * day, forKey: UpdateCheck.Keys.lastCheck)
        let check = await launch()
        XCTAssertEqual(requests, 1)
        await activate(check)
        XCTAssertEqual(requests, 1)
    }

    /// Launch: the Help menu makes the instance and the app becomes active
    /// before the first window is drawn. Neither asks GitHub nor writes.
    func testNothingHappensBeforeADocumentIsOnScreen() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        let check = await launch(showsDocument: false)
        await activate(check)
        XCTAssertEqual(requests, 0)
        XCTAssertEqual(storedKeys(), [UpdateCheck.Keys.weekly])
        check.documentDrawn(in: window)
        await check.running?.value
        XCTAssertEqual(requests, 1)
    }

    // MARK: - A new version

    func testTheMarkIsPutAwayForOneVersion() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        answer = "1.20"
        let check = await launch()
        XCTAssertEqual(check.markedVersion, "1.20")
        check.hideMark()
        XCTAssertNil(check.markedVersion)
        XCTAssertEqual(check.newVersion, "1.20", "Help still names it")

        let next = await launch()
        XCTAssertNil(next.markedVersion, "put away for good")
        XCTAssertEqual(next.newVersion, "1.20", "known without another request")
        XCTAssertEqual(requests, 1)

        now += 7 * day
        answer = "1.21"
        let later = await launch()
        XCTAssertEqual(later.markedVersion, "1.21")
    }

    /// Checked by hand without the weekly check: the answer is for this
    /// launch. The next one can ask again and shows no mark.
    func testAVersionFoundByHandIsNotKeptWithoutTheWeeklyCheck() async {
        answer = "1.20"
        let check = await launch()
        _ = await check.checkNow()
        XCTAssertEqual(check.markedVersion, "1.20")
        let next = await launch()
        XCTAssertNil(next.newVersion)
        next.setWeekly(true)
        await next.running?.value
        XCTAssertEqual(next.markedVersion, "1.20", "known without another request")
        XCTAssertEqual(requests, 1)
    }

    func testTheMarkGoesWithTheUpdate() async {
        suite.defaults.set(true, forKey: UpdateCheck.Keys.weekly)
        answer = "1.20"
        let old = await launch()
        XCTAssertEqual(old.markedVersion, "1.20")
        let updated = await launch(version: "1.20")
        XCTAssertNil(updated.markedVersion)
        XCTAssertNil(updated.newVersion)
    }

    func testOnlyAHigherNumberIsANewVersion() {
        let cases: [(String?, String, Bool)] = [
            ("1.20", "1.19", true), ("1.19.1", "1.19", true), ("2.0", "1.19.9", true), ("1.10", "1.9.1", true),
            ("1.19", "1.19", false), ("1.19.0", "1.19", false), ("1.19", "1.19.0", false), ("1.9.1", "1.10", false),
            ("1.18.2", "1.19", false), (nil, "1.19", false), ("nightly", "1.19", false), ("1.20-beta", "1.19", false),
            ("", "1.19", false), ("1..20", "1.19", false), ("1.19.0.0.0", "1.19", false),
            (Array(repeating: "9", count: 5000).joined(separator: "."), "1.19", false),
        ]
        for (latest, current, isNew) in cases {
            XCTAssertEqual(UpdateCheck.newer(latest, than: current), isNew ? latest : nil, "\(latest ?? "nil") > \(current)")
        }
    }

    /// Everything the check keeps on the Mac. PRIVACY.md names the date; a
    /// new stored value needs the privacy text looked at first.
    func testWhatIsStored() async {
        _ = await launch()
        answer = "1.20"
        let check = await launch()
        check.questionShown()
        check.setWeekly(true)
        await check.running?.value
        check.hideMark()
        XCTAssertEqual(storedKeys(), ["updateCheck.hasRunBefore", "updateCheck.hiddenVersion", "updateCheck.lastCheck",
                                      "updateCheck.lastCheckFailed", "updateCheck.latestVersion", "updateCheck.weekly"])
    }

    private func storedKeys() -> [String] {
        (suite.defaults.persistentDomain(forName: suite.suiteName) ?? [:]).keys.sorted()
    }

    // MARK: - Homebrew

    /// Homebrew's records as `brew install --cask` leaves them: a link per
    /// version to where the app was put.
    func testAHomebrewInstallIsKnownByHomebrewsOwnLink() throws {
        let files = FileManager.default
        let folder = suite.directory
        let app = folder.appendingPathComponent("Applications/QuickMD.app")
        let downloaded = folder.appendingPathComponent("Downloads/QuickMD.app")
        let version = folder.appendingPathComponent("Caskroom/quickmd/1.19")
        for url in [app, downloaded, version, folder.appendingPathComponent("Caskroom/quickmd/.metadata")] {
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        }
        let caskrooms = [folder.appendingPathComponent("none").path, folder.appendingPathComponent("Caskroom").path]
        XCTAssertFalse(HomebrewInstall.contains(app, caskrooms: caskrooms), "a record without the link")

        try files.createSymbolicLink(at: version.appendingPathComponent("QuickMD.app"), withDestinationURL: app)
        XCTAssertTrue(HomebrewInstall.contains(app, caskrooms: caskrooms))
        XCTAssertFalse(HomebrewInstall.contains(downloaded, caskrooms: caskrooms), "a downloaded copy beside it")
        XCTAssertFalse(HomebrewInstall.contains(app, caskrooms: [caskrooms[0]]), "no Homebrew")
    }

    func testTheAlertOfAHomebrewInstallNamesTheCommand() {
        XCTAssertEqual(UpdateStatusText.available(version: "1.20"), "QuickMD 1.20 is available")
        XCTAssertEqual(UpdateStatusText.homebrew(command: HomebrewInstall.upgradeCommand),
                       "This copy was installed with Homebrew. To update it, run this in Terminal:\n"
                       + "brew upgrade --cask b451c/quickmd/quickmd")
    }
}
#endif
