import CryptoKit
import Foundation

enum PhotoHasher {
    static func sha256(fileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: data)
        }
        return hex(hasher.finalize())
    }

    static func sha256(livePhotoStill stillURL: URL, motion motionURL: URL) throws -> String {
        let stillHash = try sha256(fileAt: stillURL)
        let motionHash = try sha256(fileAt: motionURL)
        return sha256(
            data: Data("live-photo\u{0}\(stillHash)\u{0}\(motionHash)".utf8)
        )
    }

    private static func sha256(data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    private static func hex<Digest: Sequence>(_ digest: Digest) -> String
    where Digest.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
