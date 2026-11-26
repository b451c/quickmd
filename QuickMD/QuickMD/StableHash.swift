import Foundation

/// FNV-1a, 64 bit: a stable hash for keys that are STORED. Unlike
/// `hashValue` (seeded per process) it gives the same number in every launch
/// and on every Mac. Not cryptographic: it tells keys apart, so that what is
/// stored is a number and never the text it stands for (the paths of the
/// documents removed from the recent list; for spec T2c the anchor
/// signatures of reading positions).
///
/// Bytes as given: a caller that hashes text hashes ONE canonical form of it
/// (`RecentDocumentsStore.removalKey`: the standardized path).
enum StableHash {
    static let fnvOffsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    static let fnvPrime: UInt64 = 0x0000_0100_0000_01b3

    static func fnv1a64<Bytes: Sequence>(_ bytes: Bytes) -> UInt64 where Bytes.Element == UInt8 {
        var hash = fnvOffsetBasis
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* fnvPrime
        }
        return hash
    }

    /// The UTF-8 bytes of `string`, unnormalized.
    static func fnv1a64(_ string: String) -> UInt64 {
        fnv1a64(string.utf8)
    }
}
