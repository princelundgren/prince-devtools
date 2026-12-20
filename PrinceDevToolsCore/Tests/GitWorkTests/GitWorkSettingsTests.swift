import Foundation
import GitWork
import Testing

@Suite("GitWorkSettings")
struct GitWorkSettingsTests {
    @Test("GitWorkSettings decodes partial JSON preserving present fields, defaults missing keys, round-trips, and rejects wrong types")
    func settingsPartialDecodeAndRoundTrip() throws {
        let partial = Data("""
        {
          "rootFolders": ["/Users/example/src"],
          "maxDepth": 99
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(GitWorkSettings.self, from: partial)
        #expect(decoded.rootFolders == ["/Users/example/src"])
        #expect(decoded.maxDepth == GitWorkSettings.maxAllowedDepth)
        #expect(decoded.checkOtherBranches == true)

        let empty = try JSONDecoder().decode(GitWorkSettings.self, from: Data("{}".utf8))
        #expect(empty == GitWorkSettings())

        let full = GitWorkSettings(
            rootFolders: ["/Users/example/work", "/Users/example/oss"],
            maxDepth: 2,
            checkOtherBranches: false)
        let encoded = try JSONEncoder().encode(full)
        let roundTripped = try JSONDecoder().decode(GitWorkSettings.self, from: encoded)
        #expect(roundTripped == full)

        let badType = Data(#"{"maxDepth": "deep"}"#.utf8)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(GitWorkSettings.self, from: badType)
        }
    }
}
