import XCTest
import CoreText
import CryptoKit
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
/// - every script, with the version it states; for Mermaid's bundle, every
///   package a marker finds in it and every notice it keeps must be listed
///   in `mermaid-THIRD-PARTY-NOTICES.txt`, generated for the same version;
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
        for name in [BundledDocuments.acknowledgementsFileName, "mermaid-LICENSE.txt", Self.mermaidNoticesName] {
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

    /// Every script: known, and the component named with the version the
    /// file states.
    func testEveryBundledScriptIsNamedWithItsVersion() throws {
        let text = try document()
        let scriptExtensions: Set<String> = ["js", "mjs", "css", "wasm"]
        let scripts = files(under: Self.sources).filter { scriptExtensions.contains($0.pathExtension.lowercased()) }
        XCTAssertTrue(scripts.contains { $0.lastPathComponent == "mermaid.min.js" }, "the scan found Mermaid")
        for script in scripts {
            guard script.lastPathComponent == "mermaid.min.js" else {
                XCTFail("\(relativePath(script)): a bundled script this test does not know; name it in Acknowledgements.md and here")
                continue
            }
            let version = try mermaidVersion(in: String(contentsOf: script, encoding: .utf8))
            XCTAssertTrue(text.contains("Mermaid \(version),"), "Acknowledgements.md does not name Mermaid \(version)")
        }
    }

    // MARK: - What Mermaid's bundle carries

    /// The notices of every package inside `mermaid.min.js`
    /// (`Resources/mermaid-THIRD-PARTY-NOTICES.txt`; generator and its input
    /// list: docs notes of spec T8).
    private static let mermaidNoticesName = "mermaid-THIRD-PARTY-NOTICES.txt"

    /// Strings that exist in `mermaid.min.js` only because a package's code is
    /// in it, each found in that package's own sources (the bundle's source
    /// map, or for a package inside another one's prebuilt file, its own
    /// published code) and nowhere else. Reviewer's five first: note that
    /// `this.chevrotainLexer=new` is Langium's code (its lexer builds
    /// Chevrotain's), so Chevrotain has markers of its own. Packages inside
    /// another one's prebuilt file: heap (cytoscape), path-data-parser and
    /// points-on-curve (Rough.js); lodash, gl-matrix, hachure-fill and
    /// points-on-path have no string of their own in the bundle.
    private static let bundledPackageMarkers: [(marker: String, package: String)] = [
        ("katex-display", "katex"),
        ("dayjs_plugin_isoWeek", "dayjs"),
        ("langiumDocumentFactory", "langium"),
        ("this.chevrotainLexer=new", "langium"),
        ("marked(): input parameter", "marked"),
        ("The path does not start with the walker's top Rule!", "chevrotain"),
        ("Range out of order in character class", "@chevrotain/regexp-to-ast"),
        ("Invalid production type encountered", "chevrotain-allstar"),
        ("data-tt-policy-suffix", "dompurify"),
        ("node shape can not be used at small sizes so", "cytoscape"),
        ("cytoscapeCoseBilkent", "cytoscape-cose-bilkent"),
        ("Edge owner graph or owner graph manager is null!", "layout-base"),
        ("invalid format: ", "d3-format"),
        ("too late; already running", "d3-transition"),
        ("http://www.w3.org/2000/xmlns/", "d3-selection"),
        ("Cannot set a named edge when isMultigraph = false", "dagre-d3-es"),
        ("can not read an implicit mapping pair; a colon is missed", "js-yaml"),
        ("Cannot change both RGB and HSL channels at the same time", "khroma"),
        ("lodash modularize exports=\"es\" -o ./", "lodash-es"),
        ("zigzag-line", "roughjs"),
        ("A curve must have at least three points.", "points-on-curve"),
        ("Path data ended short", "path-data-parser"),
        ("lo must be non-negative", "heap"),
        ("Random bytes length must be >= 16", "uuid"),
        ("Initial bisect points must have opposite signs", "@upsetjs/venn.js"),
        ("In a Browser environments only Uint8Arrays are supported.", "vscode-jsonrpc"),
        ("Unknown change event received", "vscode-languageserver-textdocument"),
        ("[UriError]: Scheme contains illegal characters.", "vscode-uri"),
        ("Path must be a string. Received ", "path-browserify"),
        ("Multiple root nodes are not allowed in a treemap.", "@mermaid-js/parser"),
    ]

    /// The version `mermaid.min.js` states (`version:"11.14.0"`).
    private func mermaidVersion(in bundle: String) throws -> String {
        let range = try XCTUnwrap(bundle.range(of: #"version:"[0-9]+\.[0-9]+\.[0-9]+""#, options: .regularExpression))
        return String(bundle[range].dropFirst("version:\"".count).dropLast())
    }

    /// The notices file is shipped, is for the bundle's Mermaid version, and
    /// lists (with a licence block) every package whose code a marker finds
    /// in the bundle and every package whose notice the bundle keeps; the
    /// document points at it.
    func testTheMermaidNoticesCoverEveryPackageTheBundleCarries() throws {
        let bundle = try String(contentsOf: Self.sources.appendingPathComponent("Resources/mermaid.min.js"), encoding: .utf8)
        let notices = try String(contentsOf: Self.sources.appendingPathComponent("Resources/\(Self.mermaidNoticesName)"),
                                 encoding: .utf8)
        let version = try mermaidVersion(in: bundle)
        XCTAssertTrue(notices.hasPrefix("Third-party software in mermaid.min.js (Mermaid \(version))\n"),
                      "the notices are for another Mermaid than the bundle's \(version): regenerate them")
        XCTAssertTrue(try document().contains("`\(Self.mermaidNoticesName)`"), "Acknowledgements.md points at the notices")
        let shipped = Self.builtApp.appendingPathComponent("Contents/Resources/\(Self.mermaidNoticesName)")
        XCTAssertEqual(try? Data(contentsOf: shipped), notices.data(using: .utf8), "the built app carries the notices")

        // The package list: "  name version (licence)" lines after "Packages (N):".
        let lines = notices.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let listStart = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("Packages (") })
        let listed = lines[(listStart + 1)...].prefix { $0.hasPrefix("  ") }.map { String($0.dropFirst(2)) }
        XCTAssertEqual(lines[listStart], "Packages (\(listed.count)):")
        let headers = Set(lines.filter { !$0.hasPrefix(" ") })
        for entry in listed {
            XCTAssertTrue(headers.contains(entry), "\(entry) has no licence block")
        }
        func isListed(_ package: String) -> Bool { listed.contains { $0.hasPrefix(package + " ") } }

        var found = 0
        for (marker, package) in Self.bundledPackageMarkers where bundle.contains(marker) {
            found += 1
            XCTAssertTrue(isListed(package), "mermaid.min.js carries \(package) (\"\(marker)\"): not in the notices")
        }
        XCTAssertGreaterThanOrEqual(found, Self.bundledPackageMarkers.count - 2,
                                    "the markers no longer match the bundle: refresh the table with the new Mermaid")

        // esbuild keeps some packages' legal comments in one closing block.
        let block = try XCTUnwrap(bundle.range(of: "/*! Bundled license information:"), "the bundle's notices block")
        let kept = bundle[block.upperBound...].split(separator: "\n")
            .filter { !$0.hasPrefix(" ") && $0.hasSuffix(":") && $0.contains("/") }
            .map { String($0.prefix { $0 != "/" }) }
        XCTAssertFalse(kept.isEmpty)
        for package in kept {
            XCTAssertTrue(isListed(package), "the bundle keeps the notice of \(package): not in the notices")
        }

        // Found by review in the bundle's sources: a notice with its own
        // holder (copied with the MIT text) and a code-origin link (listed).
        let linkOnly = try XCTUnwrap(notices.range(of: "Code credited in the sources only by a link or a reference"))
        XCTAssertTrue(notices[..<linkOnly.lowerBound].contains("Copyright 2025 Y. Daveluy"), "Langium's profiler.ts notice")
        XCTAssertTrue(notices[linkOnly.upperBound...].contains("dagre-d3-es (util.js): Rectangle intersection algorithm from:"),
                      "dagre-d3-es's rectangle-intersection link")
    }

    /// What each licence kind's text must contain: its own identifying line
    /// and a length a little below the shortest real text of that kind in
    /// the file (so a body cut to its first lines fails).
    private static let licenceBodies: [(kind: String, phrases: [String], minimumLength: Int)] = [
        ("MIT", ["Permission is hereby granted"], 900),
        ("ISC", ["Permission to use, copy, modify"], 650),
        ("BSD-3-Clause", ["Redistribution and use"], 1300),
        ("Apache-2.0", ["Apache License", "TERMS AND CONDITIONS"], 10000),
        ("MPL-2.0", ["Mozilla Public License"], 15000),
        ("OFL-1.1", ["SIL OPEN FONT LICENSE"], 4000),
    ]

    /// The blocks of the notices file, pinned: when Mermaid (or what the
    /// generator finds in it) changes, the file is regenerated and this
    /// number with it.
    private static let mermaidNoticeBlocks = 56

    /// Every package the notices cover, as its title reads ("name version
    /// (licence)", `[inside …]` for one inside another's prebuilt file),
    /// pinned: 79 packages sit in 48 licence blocks, many of them sharing a
    /// block, so the block count alone does not see one title dropped from a
    /// shared block. Regenerated notices update this list.
    private static let mermaidNoticePackages: [String] = [
        "@braintree/sanitize-url 7.1.1 (MIT)",
        "@chevrotain/cst-dts-gen 11.1.1 (Apache-2.0)",
        "@chevrotain/gast 11.1.1 (Apache-2.0)",
        "@chevrotain/regexp-to-ast 11.1.1 (Apache-2.0)",
        "@chevrotain/utils 11.1.1 (Apache-2.0)",
        "@iconify/utils 3.0.2 (MIT)",
        "@mermaid-js/parser 1.1.0 (MIT)",
        "@upsetjs/venn.js 2.0.0 (MIT)",
        "chevrotain 11.1.1 (Apache-2.0)",
        "chevrotain-allstar 0.3.1 (MIT)",
        "cose-base 1.0.3 (MIT)",
        "cose-base 2.2.0 (MIT)",
        "cytoscape 3.33.1 (MIT)",
        "cytoscape-cose-bilkent 4.1.0 (MIT)",
        "cytoscape-fcose 2.2.0 (MIT)",
        "d3 7.9.0 (ISC)",
        "d3-array 2.12.1 (BSD-3-Clause)",
        "d3-array 3.2.4 (ISC)",
        "d3-axis 3.0.0 (ISC)",
        "d3-brush 3.0.0 (ISC)",
        "d3-chord 3.0.1 (ISC)",
        "d3-color 3.1.0 (ISC)",
        "d3-contour 4.0.2 (ISC)",
        "d3-delaunay 6.0.4 (ISC)",
        "d3-dispatch 3.0.1 (ISC)",
        "d3-drag 3.0.0 (ISC)",
        "d3-dsv 3.0.1 (ISC)",
        "d3-ease 3.0.1 (BSD-3-Clause)",
        "d3-fetch 3.0.1 (ISC)",
        "d3-force 3.0.0 (ISC)",
        "d3-format 3.1.0 (ISC)",
        "d3-geo 3.1.1 (ISC)",
        "d3-hierarchy 3.1.2 (ISC)",
        "d3-interpolate 3.0.1 (ISC)",
        "d3-path 1.0.9 (BSD-3-Clause)",
        "d3-path 3.1.0 (ISC)",
        "d3-polygon 3.0.1 (ISC)",
        "d3-quadtree 3.0.1 (ISC)",
        "d3-random 3.0.1 (ISC)",
        "d3-sankey 0.12.3 (BSD-3-Clause)",
        "d3-scale 4.0.2 (ISC)",
        "d3-scale-chromatic 3.1.0 (ISC)",
        "d3-selection 3.0.0 (ISC)",
        "d3-shape 1.3.7 (BSD-3-Clause)",
        "d3-shape 3.2.0 (ISC)",
        "d3-time 3.1.0 (ISC)",
        "d3-time-format 4.1.0 (ISC)",
        "d3-timer 3.0.1 (ISC)",
        "d3-transition 3.0.1 (ISC)",
        "d3-zoom 3.0.0 (ISC)",
        "dagre-d3-es 7.0.14 (MIT)",
        "dayjs 1.11.19 (MIT)",
        "dompurify 3.3.1 ((MPL-2.0 OR Apache-2.0))",
        "gl-matrix 3.4.4 (MIT) [inside cytoscape 3.33.1]",
        "hachure-fill 0.5.2 (MIT) [inside roughjs 4.6.6]",
        "heap 0.2.7 (MIT) [inside cytoscape 3.33.1]",
        "internmap 2.0.3 (ISC)",
        "js-yaml 4.1.1 (MIT)",
        "katex 0.16.25 (MIT)",
        "khroma 2.1.0 (no licence in package.json; its licence file: MIT)",
        "langium 4.2.0 (MIT)",
        "layout-base 1.0.2 (MIT)",
        "layout-base 2.0.1 (MIT)",
        "lodash 4.17.21 (MIT) [inside cytoscape 3.33.1]",
        "lodash-es 4.17.23 (MIT)",
        "marked 16.3.0 (MIT)",
        "path-browserify 1.0.1 (MIT)",
        "path-data-parser 0.1.0 (MIT) [inside roughjs 4.6.6]",
        "points-on-curve 0.2.0 (MIT) [inside roughjs 4.6.6]",
        "points-on-path 0.2.1 (MIT) [inside roughjs 4.6.6]",
        "roughjs 4.6.6 (MIT)",
        "stylis 4.3.6 (MIT)",
        "ts-dedent 2.2.0 (MIT)",
        "uuid 11.1.0 (MIT)",
        "vscode-jsonrpc 8.2.0 (MIT)",
        "vscode-languageserver-protocol 3.17.5 (MIT)",
        "vscode-languageserver-textdocument 1.0.12 (MIT)",
        "vscode-languageserver-types 3.17.5 (MIT)",
        "vscode-uri 3.1.0 (MIT)",
    ]

    /// The package titles of the notices, in the list and in the licence
    /// blocks, are exactly the pinned 79, and "Packages (N)" counts the
    /// titles the blocks hold. Dropping one package from a shared block
    /// (title, list line and count together) fails here.
    func testTheMermaidNoticesCoverThePinnedPackages() throws {
        let notices = try String(contentsOf: Self.sources.appendingPathComponent("Resources/\(Self.mermaidNoticesName)"),
                                 encoding: .utf8)
        let lines = notices.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let title = #"^@?[a-z0-9][\w.\-]*(/[\w.\-]+)? [0-9]+\.[0-9]+\.[0-9]+ \(.+\)( \[inside [^\]]+\])?$"#
        let rule = String(repeating: "=", count: 72)
        let rules = lines.indices.filter { lines[$0] == rule }
        var inBlocks: [String] = []
        for pair in stride(from: 0, to: rules.count - 1, by: 2) {
            inBlocks += lines[(rules[pair] + 1)..<rules[pair + 1]].filter { $0.range(of: title, options: .regularExpression) != nil }
        }
        let listStart = try XCTUnwrap(lines.firstIndex { $0.hasPrefix("Packages (") })
        let listed = lines[(listStart + 1)...].prefix { $0.hasPrefix("  ") }.map { String($0.dropFirst(2)) }

        XCTAssertEqual(Self.mermaidNoticePackages.count, 79)
        XCTAssertEqual(inBlocks.sorted(), Self.mermaidNoticePackages.sorted(), "the licence blocks' package titles")
        XCTAssertEqual(listed.sorted(), Self.mermaidNoticePackages.sorted(), "the package list")
        XCTAssertEqual(lines[listStart], "Packages (\(inBlocks.count)):", "the count is the blocks' titles")
    }

    /// Every block of the notices carries a real licence text for the kind
    /// its title names (a file of titles without texts fails), the number of
    /// blocks is the generated one, and the file was generated for THIS
    /// `mermaid.min.js`: the SHA-256 in its header is the bundled file's, so
    /// a Mermaid update without regenerated notices fails here. The two
    /// closing sections (link-only credits, the bundle's own legal block)
    /// name no licence.
    func testEveryMermaidNoticeBlockCarriesItsLicenceText() throws {
        let bundle = try Data(contentsOf: Self.sources.appendingPathComponent("Resources/mermaid.min.js"))
        let notices = try String(contentsOf: Self.sources.appendingPathComponent("Resources/\(Self.mermaidNoticesName)"),
                                 encoding: .utf8)
        let digest = SHA256.hash(data: bundle).map { String(format: "%02x", $0) }.joined()
        let lines = notices.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines.dropFirst().first, "mermaid.min.js SHA-256: \(digest)",
                       "the notices were generated for another mermaid.min.js: regenerate them")

        let rule = String(repeating: "=", count: 72)
        let rules = lines.indices.filter { lines[$0] == rule }
        XCTAssertEqual(rules.count % 2, 0, "every block has a title between two rules")
        XCTAssertEqual(rules.count / 2, Self.mermaidNoticeBlocks, "the number of blocks changed: regenerate and pin")
        let unlicensed: Set<String> = ["Code credited in the sources only by a link or a reference to where it came from",
                                       "Notices kept at the end of mermaid.min.js itself"]
        for pair in stride(from: 0, to: rules.count - 1, by: 2) {
            let titles = Array(lines[(rules[pair] + 1)..<rules[pair + 1]])
            let end = pair + 2 < rules.count ? rules[pair + 2] : lines.count
            let body = lines[(rules[pair + 1] + 1)..<end].joined(separator: "\n")
            let title = titles.first ?? ""
            XCTAssertFalse(titles.isEmpty, "a block without a title at line \(rules[pair] + 1)")
            if unlicensed.contains(title) {
                XCTAssertFalse(body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(title): empty")
                continue
            }
            // The licence a title names: in its last parentheses, before an `[inside ...]`.
            let specs = titles.compactMap { line -> String? in
                let core = line.range(of: " [inside ").map { String(line[..<$0.lowerBound]) } ?? line
                guard core.hasSuffix(")"), let open = core.range(of: " (", options: .backwards) else { return nil }
                return String(core[open.upperBound...].dropLast())
            }
            let kinds = Self.licenceBodies.filter { kind in
                specs.contains { $0.range(of: #"(?<![\w-])"# + NSRegularExpression.escapedPattern(for: kind.kind) + #"(?![\w-])"#,
                                           options: .regularExpression) != nil }
            }
            XCTAssertFalse(kinds.isEmpty, "\(title): names no licence this test knows (\(specs))")
            for kind in kinds {
                for phrase in kind.phrases {
                    XCTAssertTrue(body.contains(phrase), "\(title): no \(kind.kind) text (\"\(phrase)\" missing)")
                }
                XCTAssertGreaterThanOrEqual(body.count, kind.minimumLength, "\(title): its \(kind.kind) text is cut short")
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

    /// THE predicate's text step: strictly inside the bundle, in the
    /// spellings text alone can tell (`/private/var` for `/var`, a directory
    /// URL, `.` segments, either Unicode form); nothing else. The bundle here
    /// is not on disk, so these answers are the text's.
    func testTheBundledDocumentPredicate() {
        let app = URL(fileURLWithPath: "/Applications/QuickMD-NotInstalled.app", isDirectory: true)
        func file(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: false) }
        let inside = file("/Applications/QuickMD-NotInstalled.app/Contents/Resources/Acknowledgements.md")
        XCTAssertTrue(BundledDocuments.contains(inside, inBundleAt: app))
        XCTAssertTrue(BundledDocuments.contains(inside, inBundleAt: URL(fileURLWithPath: "/Applications/QuickMD-NotInstalled.app/")))
        XCTAssertTrue(BundledDocuments.contains(file("/Applications/QuickMD-NotInstalled.app/./Contents//Resources/A.md"),
                                                inBundleAt: app), "`.` and empty segments")
        let app2 = URL(fileURLWithPath: "/Applications/QuickMD.app", isDirectory: true)
        XCTAssertFalse(BundledDocuments.contains(file("/Applications/QuickMD.app"), inBundleAt: app2),
                       "the bundle folder itself is not a document")
        XCTAssertFalse(BundledDocuments.contains(file("/Applications/QuickMD-NotInstalled.app2/Notes.md"), inBundleAt: app),
                       "a name that only starts like the bundle")
        XCTAssertFalse(BundledDocuments.contains(file("/Users/x/Notes.md"), inBundleAt: app))
        XCTAssertFalse(BundledDocuments.contains(file("/Users/x/../../Applications/QuickMD-NotInstalled.app/Contents/A.md"),
                                                 inBundleAt: app), "`..` is never folded as text: only the disk can")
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
        let runnerFile = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/A.md")
        XCTAssertTrue(BundledDocuments.contains(runnerFile))
        XCTAssertTrue(BundledDocuments.textuallyContains(runnerFile))
        XCTAssertFalse(BundledDocuments.contains(FileManager.default.temporaryDirectory.appendingPathComponent("A.md")))
        XCTAssertFalse(BundledDocuments.textuallyContains(FileManager.default.temporaryDirectory.appendingPathComponent("A.md")))
    }

    /// A fake bundle in a temporary folder, with a folder beside it:
    /// `Fake.app/Contents/{Info.plist, Resources/A.md}`, `Other.md`.
    private func makeFakeBundle() throws -> (folder: URL, bundle: URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("BundledDocuments-\(UUID().uuidString)", isDirectory: true)
        let resources = folder.appendingPathComponent("Fake.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        for path in ["Fake.app/Contents/Resources/A.md", "Fake.app/Contents/Info.plist", "Other.md"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(path))
        }
        return (folder, folder.appendingPathComponent("Fake.app", isDirectory: true))
    }

    /// The disk step, with spellings this test makes itself (true on any
    /// macOS): a symlinked spelling, `..` after a symlink (the system's
    /// meaning, which text folding gets wrong), a symlink to the file itself,
    /// a file not yet there; and the ways out stay out.
    func testAnotherSpellingOnDiskOfAFileInTheBundleIsInside() throws {
        let (folder, bundle) = try makeFakeBundle()
        let manager = FileManager.default
        func at(_ path: String) -> URL { folder.appendingPathComponent(path) }
        try manager.createSymbolicLink(at: at("Link.app"), withDestinationURL: bundle)
        try manager.createSymbolicLink(at: at("res"), withDestinationURL: bundle.appendingPathComponent("Contents/Resources"))
        try manager.createSymbolicLink(at: at("alias.md"), withDestinationURL: bundle.appendingPathComponent("Contents/Resources/A.md"))

        for path in ["Link.app/Contents/Resources/A.md", "res/A.md", "alias.md", "res/../Info.plist",
                     "Fake.app/Contents/../Contents/Resources/A.md", "Link.app/Contents/Resources/New.md"] {
            XCTAssertTrue(BundledDocuments.contains(at(path), inBundleAt: bundle), "\(path) is inside the bundle")
        }
        // Folded as text, `res/../Info.plist` would be `Info.plist` beside the
        // bundle; the disk says `Fake.app/Contents/Info.plist`. So the text
        // keeps `..` as written.
        XCTAssertTrue(BundledDocuments.lexicalPath(at("res/../Info.plist").path).hasSuffix("/res/../Info.plist"))
        for path in ["Other.md", "Fake.app/Contents/Resources/../../../Other.md", "res/../../../Other.md", "Missing/A.md"] {
            XCTAssertFalse(BundledDocuments.contains(at(path), inBundleAt: bundle), "\(path) is outside the bundle")
        }
        XCTAssertTrue(BundledDocuments.contains(at("Fake.app/Contents/Resources/A.md"), inBundleAt: at("Link.app")),
                      "the bundle itself named through a symlink")
    }

    /// The Data volume's firmlinked spelling (`/System/Volumes/Data/…`) of a
    /// file inside the bundle is inside. A firmlink is the system's own
    /// mapping and differs between macOS versions, so this is checked only
    /// where the system itself (`canonicalPathKey`, not our code) maps the
    /// Data-volume spelling of the bundle back to its usual one; skipped,
    /// with what it found, elsewhere.
    func testTheDataVolumeSpellingIsInsideWhereTheSystemMapsIt() throws {
        let (_, bundle) = try makeFakeBundle()
        let usual = try XCTUnwrap(try bundle.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data" + usual, isDirectory: true)
        let mapped = (try? dataVolume.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath
        try XCTSkipUnless(mapped == usual, "the system maps \(dataVolume.path) to \(mapped ?? "nothing"), "
                                           + "not to \(usual): no firmlinked spelling of the bundle here")
        XCTAssertTrue(BundledDocuments.contains(dataVolume.appendingPathComponent("Contents/Resources/A.md"), inBundleAt: bundle),
                      "the firmlinked Data-volume spelling")
    }

    /// A case-insensitive volume answers to any letter case: the disk step
    /// takes it. Skipped where the temporary folder's volume is
    /// case-sensitive (there another case is another file).
    func testACaseDifferentSpellingOnACaseInsensitiveVolumeIsInside() throws {
        let (folder, bundle) = try makeFakeBundle()
        let caseSensitive = try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
        try XCTSkipIf(caseSensitive != false, "the temporary folder's volume is case-sensitive: no other spelling to test")
        let spelled = folder.appendingPathComponent("FAKE.APP/contents/RESOURCES/a.md")
        XCTAssertTrue(FileManager.default.fileExists(atPath: spelled.path))
        XCTAssertTrue(BundledDocuments.contains(spelled, inBundleAt: bundle))
        XCTAssertTrue(BundledDocuments.contains(folder.appendingPathComponent("Fake.app/Contents/Resources/A.md"),
                                                inBundleAt: folder.appendingPathComponent("fake.app")),
                      "the bundle in another case")
        XCTAssertFalse(BundledDocuments.contains(folder.appendingPathComponent("OTHER.md"), inBundleAt: bundle))
    }

    /// The disk is asked at most once per path: a second question is the
    /// remembered answer, and a path the text decides never reaches it.
    func testADocumentPathIsResolvedOnce() throws {
        let (folder, bundle) = try makeFakeBundle()
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("Link.app"), withDestinationURL: bundle)
        let location = BundledDocuments.Location(bundle)
        let memo = BundledDocuments.Memo()
        var resolves = 0
        func ask(_ path: String) -> Bool {
            BundledDocuments.contains(folder.appendingPathComponent(path), in: location, memo: memo) { url in
                resolves += 1
                return BundledDocuments.canonicalPath(of: url)
            }
        }
        XCTAssertTrue(ask("Fake.app/Contents/Resources/A.md"))
        XCTAssertEqual(resolves, 0, "the text decided")
        XCTAssertTrue(ask("Link.app/Contents/Resources/A.md"))
        XCTAssertTrue(ask("Link.app/Contents/Resources/A.md"))
        XCTAssertFalse(ask("Other.md"))
        XCTAssertFalse(ask("Other.md"))
        XCTAssertEqual(resolves, 2, "one resolve per path")
    }

    /// One open of an ordinary document asks up to three times: AppKit's
    /// note (the document's URL), the window (the same URL) and
    /// `RecentDocumentsStore.register` (its `entryURL`: `.` dropped,
    /// `/private/var` written `/var`). With the other spellings the system may
    /// report (either Unicode form, a `/private` one) it is still ONE disk
    /// resolution: the remembered answer is keyed by the same text rule. A
    /// `..` spelling is its own key (only the disk can fold it).
    func testOneOpenOfADocumentResolvesItOnce() throws {
        let (folder, bundle) = try makeFakeBundle()
        let name = "Cafe\u{301} notes.md"
        let file = folder.appendingPathComponent(name)
        try Data("x".utf8).write(to: file)
        let location = BundledDocuments.Location(bundle)
        let memo = BundledDocuments.Memo()
        var resolves = 0
        func ask(_ url: URL) -> Bool {
            BundledDocuments.contains(url, in: location, memo: memo) { url in
                resolves += 1
                return BundledDocuments.canonicalPath(of: url)
            }
        }
        let opened = URL(fileURLWithPath: folder.path + "/" + name.precomposedStringWithCanonicalMapping)
        let spellings = [opened, opened, RecentDocumentsStore.entryURL(opened),
                         URL(fileURLWithPath: "/private" + RecentDocumentsStore.entryURL(opened).path),
                         URL(fileURLWithPath: folder.path + "/./" + name.decomposedStringWithCanonicalMapping)]
        for spelling in spellings {
            XCTAssertFalse(ask(spelling), "\(spelling.path) is an ordinary document")
        }
        XCTAssertEqual(resolves, 1, "one disk resolution for one open, in every spelling")
        XCTAssertFalse(ask(folder.appendingPathComponent("Fake.app/../" + name)))
        XCTAssertEqual(resolves, 2, "a `..` spelling is resolved on its own")
    }

    /// A bundled document is released at its close like any other (T10):
    /// nothing of `BundledDocuments` can hold its view. What it keeps for
    /// the session — the bundle's `Location` and the `Memo` of answers — is
    /// strings and Bools (the memo's lock aside), and the view's own answer
    /// reaches the menu as a plain Bool (`SourceEditMenuState`, a key the
    /// focused-value registry lists as plain values). A stored property
    /// added to either fails here until it is judged. Walker:
    /// `DocumentLifetimeTests.referenceOrClosure`. Negative control (checked
    /// by breaking the code on purpose): a closure stored in `Location` →
    /// fails.
    func testWhatBundledDocumentsKeepsHoldsNoDocument() throws {
        let (folder, bundle) = try makeFakeBundle()
        let location = BundledDocuments.Location(bundle)
        XCTAssertNil(DocumentLifetimeTests.referenceOrClosure(in: location))

        let memo = BundledDocuments.Memo()
        XCTAssertTrue(BundledDocuments.contains(bundle.appendingPathComponent("Contents/Resources/a.md"),
                                                in: location, memo: memo))
        XCTAssertFalse(BundledDocuments.contains(folder.appendingPathComponent("b.md"), in: location, memo: memo))
        let stored = Mirror(reflecting: memo).children.map { ($0.label ?? "_", $0.value) }
        XCTAssertEqual(stored.map(\.0), ["lock", "answers"], "a property added to the memo: judge it here")
        for (label, value) in stored where label != "lock" {
            XCTAssertNil(DocumentLifetimeTests.referenceOrClosure(in: value), "Memo.\(label)")
        }
        XCTAssertTrue(stored.first { $0.0 == "lock" }?.1 is NSLock)

        XCTAssertNil(DocumentLifetimeTests.referenceOrClosure(
            in: SourceEditMenuState(isEditing: false, isDirty: false, isSideBySide: false, isBundledDocument: true)))
    }

    /// The text step is exact only because the app's bundle has no symbolic
    /// link that could lead a path written inside it out of it.
    func testTheAppHoldsNoSymbolicLink() throws {
        let app = Self.builtApp
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.path), "needs the built app: \(app.path)")
        let enumerator = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey])
        var entries = 0
        while let url = enumerator?.nextObject() as? URL {
            entries += 1
            XCTAssertNotEqual(try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink, true,
                              "\(url.path) is a symbolic link: BundledDocuments' text step is no longer exact")
        }
        XCTAssertGreaterThan(entries, 5, "the scan read the app")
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
