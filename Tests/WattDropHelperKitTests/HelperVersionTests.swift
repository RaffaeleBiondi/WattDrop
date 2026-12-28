import CryptoKit
import WattDropKit
import XCTest

/// The app replaces an installed helper only if its version is another one. A
/// change that forgets to raise it would never reach a Mac that has the helper.
final class HelperVersionTests: XCTestCase {
    /// After a change to these files: raise `HelperContract.version`, unless only
    /// words changed, and put here what the failure prints.
    private static let recorded = "version 6: 615eb6e52b0a73de"

    private static let sources = [
        "WattDropHelper", "WattDropHelperKit", "PowerUIShim", "WattDropKit/HelperProtocol.swift", "WattDropKit/MacLid.swift",
        "WattDropKit/FanCurve.swift", "WattDropKit/FanMode.swift", "WattDropKit/TemperatureCatalog.swift", "WattDropKit/SMCReader.swift",
    ]

    func testTheVersionGoesWithTheCode() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        var hash = SHA256()
        for source in Self.sources {
            let url = root.appendingPathComponent(source)
            let inside = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL } ?? []
            let files = (url.pathExtension.isEmpty ? inside : [url])
                .filter { ["swift", "m", "h"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
            XCTAssertFalse(files.isEmpty, source)
            for file in files { hash.update(data: try Data(contentsOf: file)) }
        }
        let digest = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual("version \(HelperContract.version): \(digest)", Self.recorded)
    }
}
