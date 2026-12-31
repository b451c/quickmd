import XCTest
import UniformTypeIdentifiers

/// Every file name the app reads as Markdown (`MarkdownFileKind.extensions`)
/// opens in it from Finder, on a macOS that knows the Markdown type itself
/// as on one that does not.
///
/// macOS 27 EXPORTS `net.daringfireball.markdown` with `.md` and `.markdown`
/// only, and a system's exported type switches every app's imported
/// declaration of it off: `.mdown` and `.mkd`, named by our import alone,
/// had no type any more and opened in another editor (1.18.2). So those two
/// belong to a type of our own.
///
/// Read from the Info.plist of the app THIS run built (the scheme builds the
/// app into the test bundle's own products folder), and from its source.
final class DocumentTypesTests: XCTestCase {

    private static let markdown = "net.daringfireball.markdown"

    private static let sourcePlist = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD/Info.plist")

    private static let builtPlist = Bundle(for: DocumentTypesTests.self).bundleURL
        .deletingLastPathComponent()
        .appendingPathComponent("QuickMD.app/Contents/Info.plist")

    private struct TypeDeclaration {
        let identifier: String
        let conformsTo: [String]
        let extensions: [String]
        let mimeTypes: [String]
    }

    private func plists() throws -> [(name: String, plist: [String: Any])] {
        try [("built", Self.builtPlist), ("source", Self.sourcePlist)].map { name, url in
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
            return (name, try XCTUnwrap(plist as? [String: Any], name))
        }
    }

    private func declarations(_ key: String, in plist: [String: Any]) throws -> [TypeDeclaration] {
        try (plist[key] as? [[String: Any]] ?? []).map { declaration in
            let tags = declaration["UTTypeTagSpecification"] as? [String: Any] ?? [:]
            return TypeDeclaration(identifier: try XCTUnwrap(declaration["UTTypeIdentifier"] as? String),
                                   conformsTo: declaration["UTTypeConformsTo"] as? [String] ?? [],
                                   extensions: tags["public.filename-extension"] as? [String] ?? [],
                                   mimeTypes: tags["public.mime-type"] as? [String] ?? [])
        }
    }

    private func claims(in plist: [String: Any]) throws -> [[String: Any]] {
        try XCTUnwrap(plist["CFBundleDocumentTypes"] as? [[String: Any]])
    }

    /// `.mdown` and `.mkd` are a type we EXPORT (ours, so no other app's or
    /// system's declaration switches it off), a kind of Markdown, and it
    /// names nothing the system's own type names.
    func testTheExtensionsTheSystemsMarkdownTypeLeavesOutAreOurOwnType() throws {
        for (name, plist) in try plists() {
            let exported = try declarations("UTExportedTypeDeclarations", in: plist)
            XCTAssertEqual(exported.map(\.identifier), [MarkdownFileKind.ownTypeIdentifier], name)
            let own = try XCTUnwrap(exported.first, name)
            XCTAssertEqual(own.conformsTo, [Self.markdown], name)
            XCTAssertEqual(own.extensions, ["mdown", "mkd"], name)
            XCTAssertEqual(own.mimeTypes, [], "\(name): text/markdown stays the Markdown type's")
        }
    }

    /// The names the app reads (Open Folder, links, TextBundle's text file),
    /// the names its types declare and the types it claims are one set, and
    /// a name has ONE type: two types for one extension leave the choice to
    /// Launch Services.
    func testEveryNameTheAppReadsHasOneClaimedType() throws {
        for (name, plist) in try plists() {
            let markdownTypes = try (declarations("UTImportedTypeDeclarations", in: plist)
                + declarations("UTExportedTypeDeclarations", in: plist))
                .filter { $0.identifier == Self.markdown || $0.conformsTo.contains(Self.markdown) }
            XCTAssertEqual(markdownTypes.flatMap(\.extensions).sorted(), MarkdownFileKind.extensions.sorted(), name)
            let claim = try XCTUnwrap(try claims(in: plist).first {
                ($0["LSItemContentTypes"] as? [String])?.contains(Self.markdown) == true
            }, name)
            XCTAssertEqual(claim["LSItemContentTypes"] as? [String], markdownTypes.map(\.identifier), name)
            XCTAssertEqual(claim["CFBundleTypeRole"] as? String, "Viewer", name)
            XCTAssertEqual(claim["LSHandlerRank"] as? String, "Owner", name)
        }
    }

    /// The open panel and the document class read the types of
    /// `MarkdownDocument`: a `.mdown` file stands there exactly as a `.md`.
    /// By identifier: a type conforms only once an app that declares it is
    /// registered, and no test may count on that.
    func testTheDocumentTakesOurOwnTypeAsItTakesMarkdown() {
        XCTAssertEqual(UTType.ownMarkdown.identifier, MarkdownFileKind.ownTypeIdentifier)
        for types in [MarkdownDocument.readableContentTypes, MarkdownDocument.writableContentTypes] {
            XCTAssertEqual(types.prefix(2).map(\.identifier), [Self.markdown, MarkdownFileKind.ownTypeIdentifier])
        }
    }

    /// Control: `.md` and `.markdown` stay the common type's, declared as an
    /// import (never exported: it is not ours) with its MIME types.
    func testMarkdownItselfStaysAnImportWithItsOwnNames() throws {
        for (name, plist) in try plists() {
            let imported = try declarations("UTImportedTypeDeclarations", in: plist)
            let markdown = try XCTUnwrap(imported.first { $0.identifier == Self.markdown }, name)
            XCTAssertEqual(markdown.conformsTo, ["public.plain-text"], name)
            XCTAssertEqual(markdown.extensions, ["md", "markdown"], name)
            XCTAssertEqual(markdown.mimeTypes, ["text/markdown", "text/x-markdown"], name)
        }
    }
}
