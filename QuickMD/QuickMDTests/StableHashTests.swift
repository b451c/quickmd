import XCTest

/// `StableHash.fnv1a64`: the published FNV-1a 64 values, the same for bytes
/// and for a string's UTF-8, and no normalization of its own.
final class StableHashTests: XCTestCase {

    func testKnownFNV1a64Values() {
        // Reference values of FNV-1a 64 (offset basis 0xcbf29ce484222325,
        // prime 0x100000001b3).
        XCTAssertEqual(StableHash.fnv1a64(""), 0xcbf2_9ce4_8422_2325)
        XCTAssertEqual(StableHash.fnv1a64("a"), 0xaf63_dc4c_8601_ec8c)
        XCTAssertEqual(StableHash.fnv1a64("foobar"), 0x8594_4171_f739_67e8)
    }

    func testBytesAndStringAgree() {
        let text = "/Users/someone/Notes/żółw.md"
        XCTAssertEqual(StableHash.fnv1a64(text), StableHash.fnv1a64(Array(text.utf8)))
    }

    func testTheHashDoesNotNormalizeByItself() {
        // "é" precomposed vs "e" + combining acute: equal Strings, other bytes.
        let composed = "caf\u{00E9}"
        let decomposed = "cafe\u{0301}"
        XCTAssertEqual(composed, decomposed)
        XCTAssertNotEqual(StableHash.fnv1a64(composed), StableHash.fnv1a64(decomposed))
    }
}
