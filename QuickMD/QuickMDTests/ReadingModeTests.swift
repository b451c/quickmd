import XCTest

/// Reading Mode of one window (`ReadingMode`, #80): documents opened in it,
/// with the sidebars every window shares, and the mode entered by hand, with
/// sidebars on demand that leave no trace in the shared settings. What the window does about it (floor, growth) is in
/// `ColumnFloorTests` / `ColumnFloorControllerTests`. The document view is
/// not in the test target: what it hands to these rules is read in its source.
///
/// Negative controls (each made by hand, each fails its test):
/// - `atOpen` answering off → `testTheSettingIsTheStartValueOfAWindow`;
/// - a window opened reading that hides the sidebars →
///   `testAWindowThatOpensReadingShowsTheSharedSidebars`;
/// - one that takes a copy of the shared ones →
///   `testASidebarToggledInAWindowOpenedReadingIsToggledForAll`;
/// - the mode entered by hand sharing them too →
///   `testEnteringByHandHidesBothSidebars`,
///   `testASidebarShownAfterEnteringByHandLeavesTheSharedOnesAlone`;
/// - `isQuiet` answering `isOn` →
///   `testOnlyAWindowThatEnteredByHandIsQuiet`;
/// - the view writing a shared flag itself, or starting with Reading Mode off
///   → `testTheViewDecidesItsSidebarsInOnePlace`,
///   `testAWindowReadsTheSettingBeforeItsFirstLayoutAndSaysNothing`.
final class ReadingModeTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD")
    private let both = SidebarVisibility(documentList: true, contents: true)

    // MARK: - Open documents in Reading Mode

    func testTheSettingIsTheStartValueOfAWindow() throws {
        let suite = try TemporaryDefaults("ReadingMode")
        defer { suite.remove() }
        XCTAssertFalse(ReadingMode.atOpen(in: suite.defaults).isOn, "off by default")
        suite.defaults.set(true, forKey: ReadingMode.opensDocumentsKey)
        XCTAssertTrue(ReadingMode.atOpen(in: suite.defaults).isOn)
        suite.defaults.set(false, forKey: ReadingMode.opensDocumentsKey)
        XCTAssertFalse(ReadingMode.atOpen(in: suite.defaults).isOn)
    }

    /// The key is stored: another name would forget every reader's choice.
    func testTheSettingsNameStays() {
        XCTAssertEqual(ReadingMode.opensDocumentsKey, "openDocumentsInReadingMode")
    }

    /// The mode of a window opened with the setting on.
    private func openedReading() throws -> ReadingMode {
        let suite = try TemporaryDefaults("ReadingMode")
        defer { suite.remove() }
        suite.defaults.set(true, forKey: ReadingMode.opensDocumentsKey)
        return ReadingMode.atOpen(in: suite.defaults)
    }
    private var everyPair: [SidebarVisibility] {
        [.hidden, both, SidebarVisibility(documentList: true), SidebarVisibility(contents: true)]
    }

    func testAWindowThatOpensReadingShowsTheSharedSidebars() throws {
        let mode = try openedReading()
        for shared in everyPair { XCTAssertEqual(mode.shown(shared: shared), shared) }
    }

    /// Documents shown in a window that opened reading: the next file clicked
    /// in it opens with Documents too, and the windows opened before follow.
    /// A window that entered the mode by hand beside them does not move.
    func testASidebarToggledInAWindowOpenedReadingIsToggledForAll() throws {
        var shared = SidebarVisibility.hidden
        var first = try openedReading()
        let second = try openedReading(), byHand = ReadingMode(isOn: true)
        first.setSidebar(\.documentList, shown: true, shared: &shared)
        XCTAssertEqual(shared, SidebarVisibility(documentList: true))
        XCTAssertEqual(first.shown(shared: shared), shared)
        XCTAssertEqual(second.shown(shared: shared), shared, "a window open beside it")
        XCTAssertEqual(try openedReading().shown(shared: shared), shared, "the next document")
        XCTAssertEqual(byHand.shown(shared: shared), .hidden)
        first.setSidebar(\.documentList, shown: false, shared: &shared)
        XCTAssertEqual(shared, .hidden)
    }

    /// ⌘⇧R in a window that opened reading: its sidebars stay as they are;
    /// entering again, now by hand, hides both.
    func testLeavingAWindowOpenedReadingKeepsItsSidebars() throws {
        let opened = try openedReading()
        for shared in everyPair {
            XCTAssertEqual(ReadingMode(isOn: false).shown(shared: shared), opened.shown(shared: shared))
            XCTAssertEqual(ReadingMode(isOn: true).shown(shared: shared), .hidden)
        }
    }

    // MARK: - Entered by hand: sidebars on demand

    func testEnteringByHandHidesBothSidebars() {
        XCTAssertEqual(ReadingMode(isOn: false).shown(shared: both), both)
        XCTAssertEqual(ReadingMode(isOn: true).shown(shared: both), .hidden)
    }

    /// ⌘⇧D, then ⌘⇧T, then ⌘⇧D again in a window switched to Reading Mode:
    /// each shows or hides its own sidebar, and the shared settings never
    /// change — whatever they are.
    func testASidebarShownAfterEnteringByHandLeavesTheSharedOnesAlone() {
        for before in everyPair {
            var shared = before
            var mode = ReadingMode(isOn: true)
            mode.setSidebar(\.documentList, shown: true, shared: &shared)
            XCTAssertEqual(mode.shown(shared: shared), SidebarVisibility(documentList: true))
            mode.setSidebar(\.contents, shown: true, shared: &shared)
            XCTAssertEqual(mode.shown(shared: shared), both)
            mode.setSidebar(\.documentList, shown: false, shared: &shared)
            XCTAssertEqual(mode.shown(shared: shared), SidebarVisibility(contents: true))
            XCTAssertEqual(shared, before, "a reading window wrote the settings every window shares")
        }
    }

    /// Leaving shows exactly what the shared settings say; nothing of the
    /// reading window's own choice is left for the next entry.
    func testLeavingBringsBackTheSharedSidebarsAndTheNextEntryHidesThemAgain() {
        var shared = SidebarVisibility(contents: true)
        var mode = ReadingMode(isOn: true)
        mode.setSidebar(\.documentList, shown: true, shared: &shared)
        mode = ReadingMode(isOn: false)
        XCTAssertEqual(mode.shown(shared: shared), SidebarVisibility(contents: true))
        XCTAssertNil(mode.own)
        mode = ReadingMode(isOn: true)
        XCTAssertEqual(mode.shown(shared: shared), .hidden)
    }

    /// Outside Reading Mode a toggle is the shared setting's, as ever.
    func testOutsideReadingModeAToggleWritesTheSharedSetting() {
        var shared = SidebarVisibility.hidden
        var mode = ReadingMode(isOn: false)
        mode.setSidebar(\.contents, shown: true, shared: &shared)
        XCTAssertEqual(shared, SidebarVisibility(contents: true))
        XCTAssertEqual(mode, ReadingMode(isOn: false))
    }

    // MARK: - What asks for attention

    /// The weekly check's question and the mark of a new version: silent
    /// after entering by hand, whatever sidebars were asked for since. A
    /// window opened reading shows them, as outside the mode.
    func testOnlyAWindowThatEnteredByHandIsQuiet() throws {
        XCTAssertFalse(ReadingMode(isOn: false).isQuiet)
        XCTAssertFalse(try openedReading().isQuiet)
        var shared = both
        var byHand = ReadingMode(isOn: true)
        XCTAssertTrue(byHand.isQuiet)
        byHand.setSidebar(\.documentList, shown: true, shared: &shared)
        XCTAssertTrue(byHand.isQuiet)
    }

    /// The bar and the mark ask the rule, and nothing else does; editing
    /// hides both.
    func testTheUpdateQuestionAndMarkAskTheRule() throws {
        let lines = try code("MarkdownView.swift")
        XCTAssertEqual(lines.filter { $0.contains("isQuiet") },
                       ["if !editSession.isActive && !readingMode.isQuiet {",
                        "UpdateQuestionBar(theme: theme, isWaiting: editSession.isActive || readingMode.isQuiet)"])
        let corner = try XCTUnwrap(lines.firstIndex(of: "if !editSession.isActive && !readingMode.isQuiet {"))
        XCTAssertEqual(Array(lines[(corner + 1)...(corner + 5)]),
                       ["HStack(spacing: 8) {", "#if !APPSTORE", "UpdateMark(theme: theme)", "#endif", "if !isReadingMode {"])
    }

    // MARK: - The view (read in its source: it cannot run in a test)

    /// The code lines of an app source, comments left out.
    private func code(_ file: String) throws -> [String] {
        try String(contentsOf: Self.sources.appendingPathComponent(file), encoding: .utf8)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.hasPrefix("//") }
    }

    /// The start value is set in `init` (before the first layout), and a
    /// window that opens this way says nothing: the one toast is the toggle's.
    func testAWindowReadsTheSettingBeforeItsFirstLayoutAndSaysNothing() throws {
        let lines = try code("MarkdownView.swift")
        XCTAssertEqual(lines.filter { $0.contains("ReadingMode.atOpen(") },
                       ["_readingMode = State(initialValue: ReadingMode.atOpen(in: .standard))"])
        XCTAssertEqual(lines.filter { $0.contains("setReadingMode(") },
                       ["setReadingMode(false)", "setReadingMode(!isReadingMode)",
                        "private func setReadingMode(_ on: Bool) {"], "Esc, ⌘⇧R and nothing at open")
        XCTAssertEqual(lines.filter { $0.contains("ReadingModeText.toast(") }.count, 1)
    }

    /// The shared flags are read and written through `sharedSidebars` only,
    /// so no path of the view can show, hide or write them past the rule.
    func testTheViewDecidesItsSidebarsInOnePlace() throws {
        let lines = try code("MarkdownView.swift")
        for flag in ["isDocumentListVisible", "isToCVisible"] {
            let uses = lines.filter { $0.contains(flag) }
            XCTAssertEqual(uses.count, 3, "declared, read once, written once: \(uses)")
            XCTAssertEqual(uses.filter { $0.contains("\(flag) = newValue.") }.count, 1, "\(uses)")
        }
        XCTAssertTrue(lines.contains("setSidebar(\\.documentList, shown: !shownSidebars.documentList)"), "⌘⇧D")
        XCTAssertTrue(lines.contains("setSidebar(\\.contents, shown: !shownSidebars.contents)"), "⌘⇧T")
    }

    /// File ▸ Open Folder… chosen in a reading window shows its list there:
    /// the shared setting it writes does not reach one that entered the mode
    /// by hand. In one that opened reading this says again what it shows.
    func testAFolderChosenInAReadingWindowShowsDocumentsThere() throws {
        let app = try code("QuickMDApp.swift"), view = try code("MarkdownView.swift")
        XCTAssertEqual(app.filter { $0.contains("name: folderChosen") },
                       ["NotificationCenter.default.post(name: folderChosen, object: readersWindow)"])
        let start = try XCTUnwrap(view.firstIndex { $0.contains("OpenFolderFlow.folderChosen") })
        XCTAssertEqual(Array(view[(start + 1)...(start + 2)]),
                       ["guard isReadingMode, let window = note.object as? NSWindow, window === hostWindow else { return }",
                        "setSidebar(\\.documentList, shown: true)"])
    }

    /// The menu items stay enabled while reading.
    func testTheSidebarCommandsAreNotDisabledInReadingMode() throws {
        let lines = try code("QuickMDApp.swift")
        XCTAssertEqual(lines.filter { $0.contains("isReadingMode") },
                       ["@FocusedValue(\\.isReadingMode) var isReadingMode",
                        "Button(isReadingMode == true ? \"Exit Reading Mode\" : \"Reading Mode\") {"])
    }
}
