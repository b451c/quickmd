import XCTest
import CoreText
import SwiftUI

/// Help ▸ Acknowledgements (spec T8, owner decision O9): ONE bundled Markdown
/// document names every component that ships inside QuickMD with its
/// licence, and a document inside the app's bundle is read, never edited.
///
/// What is vendored is found by SCANNING the app's source tree (the test
/// target has no resources: files are read where this test was compiled
/// from, `#filePath`, as `MermaidTemplateTests` and `MathEngineTests` do):
/// - every top-level folder of `QuickMD/QuickMD` that is not one of QuickMD's
///   own (`ownFolders`) — today `SwiftMath`;
/// - the Objective-C originals its files say they were translated from;
/// - every font file, with its family, version and licence read from the
///   font itself (CoreText name table);
/// - every script, with the version it states, and the notices it carries;
/// - every licence file, which the document must point at by its path in
///   the app's resources and, for an MIT licence, reproduce (copyright line
///   and text).
/// A component added without an entry fails here.
///
/// "The resource is in the app" is checked on the BUILT app: the scheme
/// builds `QuickMD.app` for testing, next to this test bundle.
///
/// `SwiftMath/LICENSE` comes with the engine update to upstream dc079d8
/// (branch `feat/math-wide-scale`). Before that update it may be missing;
/// once the vendored engine is dc079d8 or later it must be there
/// (`engineHasItsOwnLicence`).
///
/// Negative controls (checked by hand when written): a 13th font, an unknown
/// `.js` in Resources, a font line without its licence, a removed MIT copyright
/// line, the Acknowledgements file dropped from the Resources phase, and an
/// engine with `MTBoxed` but no `SwiftMath/LICENSE` each fail.
final class AcknowledgementsTests: XCTestCase {

    /// `QuickMD/QuickMD`, the app's sources.
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD", isDirectory: true)
    private static let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD.xcodeproj/project.pbxproj")
    private static let documentSource = sources.appendingPathComponent("Resources")
        .appendingPathComponent(BundledDocuments.acknowledgementsFileName)

    /// QuickMD's own folders in its source tree; every other folder there is
    /// a vendored component.
    private static let ownFolders: Set<String> = ["Views", "Resources", "Assets.xcassets"]

    /// How an MIT licence's grant begins (whitespace flattened).
    private static let mitGrant = "Permission is hereby granted, free of charge, to any person obtaining a copy "
        + "of this software and associated documentation files"

    /// The app this test run built (the scheme builds it for testing).
    private static var builtApp: URL {
        Bundle(for: AcknowledgementsTests.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("QuickMD.app", isDirectory: true)
    }

    private func document() throws -> String {
        try String(contentsOf: Self.documentSource, encoding: .utf8)
    }

    /// Whitespace runs as one space (Markdown joins soft breaks).
    private func flattened(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private func files(under folder: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
        var result: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { result.append(url) }
        }
        return result.sorted { $0.path < $1.path }
    }

    private func relativePath(_ url: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(Self.sources.standardizedFileURL.path.count + 1))
    }

    // MARK: - The resource

    /// The document is in the app target's Resources phase, and the built app
    /// carries it, byte for byte, where Help ▸ Acknowledgements looks for it.
    func testTheDocumentShipsInTheAppsResources() throws {
        let source = try Data(contentsOf: Self.documentSource)
        let project = try String(contentsOf: Self.project, encoding: .utf8)
        let phaseStart = try XCTUnwrap(project.range(of: "/* Begin PBXResourcesBuildPhase section */"))
        let phaseEnd = try XCTUnwrap(project.range(of: "/* End PBXResourcesBuildPhase section */"))
        let phase = project[phaseStart.upperBound..<phaseEnd.lowerBound]
        for name in [BundledDocuments.acknowledgementsFileName, "mermaid-LICENSE.txt"] {
            XCTAssertTrue(phase.contains("/* \(name) in Resources */"), "\(name) is not in the app's Resources phase")
        }

        let app = Self.builtApp
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path),
                      "needs the app built next to the test bundle (the scheme builds it for testing): \(app.path)")
        let bundle = try XCTUnwrap(Bundle(url: app))
        let shipped = try XCTUnwrap(BundledDocuments.acknowledgementsURL(in: bundle), "Acknowledgements.md not in \(app.path)")
        XCTAssertEqual(try Data(contentsOf: shipped), source, "the built app carries the document as written")
        XCTAssertTrue(BundledDocuments.contains(shipped, inBundleAt: app), "the shipped document is a bundled document")
    }

    // MARK: - Every vendored component is named

    /// Vendored folders and the originals their files were translated from.
    func testEveryVendoredFolderAndItsOriginalsAreNamed() throws {
        let text = try document()
        let folders = try FileManager.default.contentsOfDirectory(at: Self.sources, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .map(\.lastPathComponent)
            .filter { !Self.ownFolders.contains($0) }
        XCTAssertTrue(folders.contains("SwiftMath"), "the scan found the vendored engine: \(folders)")
        for folder in folders {
            XCTAssertTrue(text.contains("## \(folder)"),
                          "vendored folder \(folder) has no section in Acknowledgements.md (if it is QuickMD's own, add it to ownFolders)")
            var originals = Set<String>()
            for file in files(under: Self.sources.appendingPathComponent(folder)) where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                for line in source.split(separator: "\n").prefix(12) {
                    guard let range = line.range(of: "Translated from an Objective-C implementation by ") else { continue }
                    originals.insert(String(line[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ". ")))
                }
            }
            for author in originals.sorted() {
                XCTAssertTrue(text.contains(author), "\(folder) says it was translated from code by \(author): not named")
            }
            if folder == "SwiftMath" {
                XCTAssertTrue(originals.contains("Kostub Deshmukh"), "the header scan read the engine's sources: \(originals)")
                XCTAssertTrue(text.contains("## iosMath"), "SwiftMath derives from iosMath: it needs its own entry")
            }
        }
    }

    /// Every font file: its family, the version the font states, and the
    /// licence its own metadata names, on one entry line.
    func testEveryBundledFontIsNamedWithItsVersionAndLicence() throws {
        let lines = try document().split(separator: "\n").map(String.init)
        let fontExtensions: Set<String> = ["otf", "ttf", "ttc", "otc", "woff", "woff2"]
        let fonts = files(under: Self.sources).filter { fontExtensions.contains($0.pathExtension.lowercased()) }
        XCTAssertEqual(fonts.count, 12, "the scan found the twelve math fonts")
        for file in fonts {
            let descriptors = try XCTUnwrap(CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])
            let font = CTFontCreateWithFontDescriptor(try XCTUnwrap(descriptors.first), 12, nil)
            func name(_ key: CFString) -> String { (CTFontCopyName(font, key) as String?) ?? "" }
            let family = name(kCTFontFamilyNameKey)
            var version = name(kCTFontVersionNameKey).trimmingCharacters(in: .whitespaces)
            if version.hasPrefix("Version ") { version.removeFirst("Version ".count) }
            version = String(version.prefix { $0 != ";" && !$0.isWhitespace })
            let metadata = [kCTFontCopyrightNameKey, kCTFontLicenseNameKey, kCTFontLicenseURLNameKey].map(name).joined(separator: " ")

            var licences: [String] = []
            if metadata.contains("GUST Font License") { licences.append("GUST Font License") }
            if metadata.localizedCaseInsensitiveContains("Open Font License") { licences.append("SIL Open Font License 1.1") }
            if metadata.contains("STIX") { licences.append("STIX Font License") }
            XCTAssertFalse(licences.isEmpty, "\(file.lastPathComponent): a licence this test does not know: \(metadata.prefix(200))")

            guard let entry = lines.first(where: { $0.contains("**\(family)**") }) else {
                XCTFail("\(file.lastPathComponent): font family \(family) is not named in Acknowledgements.md")
                continue
            }
            XCTAssertFalse(version.isEmpty, file.lastPathComponent)
            XCTAssertTrue(entry.contains(" \(version) "), "\(family): the entry does not give version \(version): \(entry)")
            for licence in licences {
                XCTAssertTrue(entry.contains(licence), "\(family): the entry does not name the \(licence): \(entry)")
            }
        }
    }

    /// Every script: the component and the version the file states, and every
    /// package whose notice the bundle carries.
    func testEveryBundledScriptIsNamedWithItsVersionAndItsBundledNotices() throws {
        let text = try document()
        let scriptExtensions: Set<String> = ["js", "mjs", "css", "wasm"]
        let scripts = files(under: Self.sources).filter { scriptExtensions.contains($0.pathExtension.lowercased()) }
        XCTAssertTrue(scripts.contains { $0.lastPathComponent == "mermaid.min.js" }, "the scan found Mermaid")
        for script in scripts {
            guard script.lastPathComponent == "mermaid.min.js" else {
                XCTFail("\(relativePath(script)): a bundled script this test does not know; name it in Acknowledgements.md and here")
                continue
            }
            let source = try String(contentsOf: script, encoding: .utf8)
            let versionRange = try XCTUnwrap(source.range(of: #"version:"[0-9]+\.[0-9]+\.[0-9]+""#, options: .regularExpression))
            let version = source[versionRange].dropFirst("version:\"".count).dropLast()
            XCTAssertTrue(text.contains("Mermaid \(version),"), "Acknowledgements.md does not name Mermaid \(version)")
            // esbuild keeps the bundled packages' notices in one closing block.
            let block = try XCTUnwrap(source.range(of: "/*! Bundled license information:"), "the notices block")
            let packages = source[block.upperBound...].split(separator: "\n")
                .filter { !$0.hasPrefix(" ") && $0.hasSuffix(":") && $0.contains("/") }
                .map { String($0.prefix { $0 != "/" }) }
            XCTAssertFalse(packages.isEmpty)
            for package in packages {
                XCTAssertTrue(text.range(of: package, options: .caseInsensitive) != nil,
                              "the Mermaid bundle carries the notice of \(package): not named")
            }
        }
    }

    /// Every licence file: pointed at by its path in the app's resources, which
    /// the built app has; an MIT licence's copyright line and text are in the
    /// document itself. `SwiftMath/LICENSE` may be missing only before the
    /// engine update to upstream dc079d8.
    func testEveryLicenceFileIsPointedAtAndShipped() throws {
        let text = try document()
        let flatText = flattened(text)
        let licences = files(under: Self.sources).filter { file in
            let name = file.lastPathComponent.uppercased()
            return name.contains("LICENSE") || name.contains("LICENCE") || name.hasPrefix("COPYING") || name == "OFL.TXT"
        }
        XCTAssertGreaterThanOrEqual(licences.count, 4, "the scan found the licence files")
        var shippedPaths: [String] = []
        for file in licences {
            let shipped = bundledPath(ofSource: relativePath(file))
            shippedPaths.append(shipped)
            XCTAssertTrue(text.contains("`\(shipped)`"), "\(relativePath(file)) is not pointed at as `\(shipped)`")
            let licence = try String(contentsOf: file, encoding: .utf8)
            // MIT (the OFL's grant starts with the same words, then "of the Font Software").
            guard flattened(licence).contains(Self.mitGrant),
                  let permission = licence.range(of: "Permission is hereby granted, free of charge") else { continue }
            for line in licence.split(separator: "\n") where line.hasPrefix("Copyright") {
                XCTAssertTrue(text.contains(line), "\(shipped): its copyright line \"\(line)\" is not in Acknowledgements.md")
            }
            XCTAssertTrue(flatText.contains(flattened(String(licence[permission.lowerBound...]))),
                          "\(shipped): the MIT text is not reproduced")
        }

        let swiftMathLicence = "SwiftMath/LICENSE"
        XCTAssertTrue(text.contains("`\(swiftMathLicence)`"), "the engine's own licence is pointed at")
        if !shippedPaths.contains(swiftMathLicence) {
            XCTAssertFalse(try engineHasItsOwnLicence(),
                           "the vendored engine is upstream dc079d8 or later, which brings SwiftMath/LICENSE: it is missing")
        }

        // Every path the document points at is in the built app.
        let app = Self.builtApp.appendingPathComponent("Contents/Resources", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path), "needs the built app: \(app.path)")
        for pointer in backtickedPaths(in: text) where pointer != swiftMathLicence || shippedPaths.contains(swiftMathLicence) {
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent(pointer).path),
                          "Acknowledgements.md points at `\(pointer)`, which the app does not carry")
        }
    }

    /// Where a licence file of the source tree lands in Contents/Resources:
    /// a file inside a `.bundle` folder with that folder; a file of
    /// `Resources/` flat; anything else under its own source folder
    /// (`SwiftMath/LICENSE`, the engine update's copy phase).
    private func bundledPath(ofSource path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        if let bundle = components.firstIndex(where: { $0.hasSuffix(".bundle") }) {
            return components[bundle...].joined(separator: "/")
        }
        if components.first == "Resources" { return components.dropFirst().joined(separator: "/") }
        return path
    }

    /// The code spans that name a bundled file (a name with a dot or a slash;
    /// the `QuickMD.app/Contents/Resources` prefix itself excluded).
    private func backtickedPaths(in text: String) -> [String] {
        text.split(separator: "`", omittingEmptySubsequences: false).enumerated()
            .filter { $0.offset % 2 == 1 }
            .map { String($0.element) }
            .filter { ($0.contains(".") || $0.contains("/")) && !$0.contains("Contents/") && !$0.contains(" ") }
    }

    /// The vendored engine is upstream SwiftMath dc079d8 or later: it
    /// DECLARES `class MTBoxed` (`\boxed`, new there), read as a declaration
    /// at the start of a line, so a comment or a string naming it does not
    /// count. That update (`feat/math-wide-scale`) adds `SwiftMath/LICENSE`;
    /// without the update the file may be missing. Temporary: removed once
    /// that branch is merged, so the pointer is then always enforced.
    private func engineHasItsOwnLicence() throws -> Bool {
        let declaration = #"^\s*(?:(?:public|open|final|internal)\s+)*class\s+MTBoxed\b"#
        for file in files(under: Self.sources.appendingPathComponent("SwiftMath")) where file.pathExtension == "swift" {
            let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            if lines.contains(where: { $0.range(of: declaration, options: .regularExpression) != nil }) { return true }
        }
        return false
    }

    // MARK: - The document itself

    /// Nothing in it reaches a local file: no picture, no link but http(s).
    /// A local target inside the app would hand a bundle file to another app
    /// and, in the sandbox, could raise the folder question (constraint 26).
    /// Plain ASCII hyphens, as the README.
    func testTheDocumentLinksNothingLocal() throws {
        let text = try document()
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: 1).parse(text)
        XCTAssertGreaterThan(blocks.count, 10)
        var links: [URL] = []
        for block in blocks {
            switch block.content {
            case .image, .imageRow:
                XCTFail("a picture in Acknowledgements.md")
            case .text(let attributed):
                links += attributed.runs.compactMap(\.link)
            default:
                break
            }
        }
        XCTAssertFalse(links.isEmpty, "the upstream links render as links")
        for link in links {
            XCTAssertTrue(["http", "https"].contains(link.scheme ?? ""), "a link that is not http(s): \(link)")
        }
        XCTAssertFalse(text.contains("\u{2014}") || text.contains("\u{2013}"), "plain ASCII hyphens only")
        XCTAssertFalse(text.contains("<img") || text.contains("]("), "no HTML pictures, no inline links to files")
    }

    // MARK: - A bundled document

    /// THE predicate, pure: strictly inside the bundle, in any spelling the
    /// system may report (`/private/var` for `/var`, `..`, a directory URL,
    /// either Unicode form); nothing else.
    func testTheBundledDocumentPredicate() {
        let app = URL(fileURLWithPath: "/Applications/QuickMD.app", isDirectory: true)
        func file(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: false) }
        let inside = file("/Applications/QuickMD.app/Contents/Resources/Acknowledgements.md")
        XCTAssertTrue(BundledDocuments.contains(inside, inBundleAt: app))
        XCTAssertTrue(BundledDocuments.contains(inside, inBundleAt: URL(fileURLWithPath: "/Applications/QuickMD.app/")))
        XCTAssertTrue(BundledDocuments.contains(file("/Users/x/../../Applications/QuickMD.app/Contents/Resources/A.md"),
                                                inBundleAt: app), "a path that climbs in")
        XCTAssertFalse(BundledDocuments.contains(file("/Applications/QuickMD.app/Contents/Resources/../../../Notes.md"),
                                                 inBundleAt: app), "a path that climbs out")
        XCTAssertFalse(BundledDocuments.contains(file("/Applications/QuickMD.app"), inBundleAt: app),
                       "the bundle folder itself is not a document")
        XCTAssertFalse(BundledDocuments.contains(file("/Applications/QuickMD.app2/Notes.md"), inBundleAt: app),
                       "a name that only starts like the bundle")
        XCTAssertFalse(BundledDocuments.contains(file("/Users/x/Notes.md"), inBundleAt: app))
        XCTAssertFalse(BundledDocuments.contains(nil, inBundleAt: app))
        XCTAssertFalse(BundledDocuments.contains(URL(string: "https://example.com/QuickMD.app/x.md"), inBundleAt: app))
        XCTAssertFalse(BundledDocuments.contains(file("/x.md"), inBundleAt: URL(fileURLWithPath: "/")),
                       "a root bundle path contains nothing")

        let translocated = URL(fileURLWithPath: "/private/var/folders/ab/T/AppTranslocation/1/d/QuickMD.app", isDirectory: true)
        XCTAssertTrue(BundledDocuments.contains(file("/var/folders/ab/T/AppTranslocation/1/d/QuickMD.app/Contents/Resources/A.md"),
                                                inBundleAt: translocated))
        XCTAssertTrue(BundledDocuments.contains(file("/private/var/folders/ab/T/AppTranslocation/1/d/QuickMD.app/Contents/A.md"),
                                                inBundleAt: URL(fileURLWithPath: "/var/folders/ab/T/AppTranslocation/1/d/QuickMD.app")))
        let composed = URL(fileURLWithPath: "/Applications/Caf\u{E9}.app", isDirectory: true)
        XCTAssertTrue(BundledDocuments.contains(file("/Applications/Cafe\u{301}.app/Contents/Resources/A.md"), inBundleAt: composed),
                      "either Unicode form of a name")

        // The running bundle (the test runner's here).
        XCTAssertTrue(BundledDocuments.contains(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/A.md")))
        XCTAssertFalse(BundledDocuments.contains(FileManager.default.temporaryDirectory.appendingPathComponent("A.md")))
    }

    /// The File menu for a bundled document: Edit Source, Edit Side by Side
    /// and Open in External Editor disabled; Print, Export and Copy Markdown
    /// stay (they read the text, which helps whoever wants the notices).
    func testABundledDocumentOffersNoEditing() {
        let bundled = SourceEditMenuState(isEditing: false, isDirty: false, isBundledDocument: true)
        XCTAssertFalse(bundled.offersSourceEdit)
        XCTAssertFalse(bundled.offersExternalEditor)
        XCTAssertTrue(bundled.allowsSavedTextCommands)
        XCTAssertFalse(bundled.canSave)

        let reading = SourceEditMenuState(isEditing: false, isDirty: false)
        XCTAssertTrue(reading.offersSourceEdit)
        XCTAssertTrue(reading.offersExternalEditor)
        let editing = SourceEditMenuState(isEditing: true, isDirty: true, isSideBySide: true)
        XCTAssertTrue(editing.offersSourceEdit, "Done Editing / Editor Only stay available")
        XCTAssertFalse(editing.offersExternalEditor, "two editors on one file")
    }
}
