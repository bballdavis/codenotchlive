import XCTest
@testable import CodeNotchLive

/// The snapshot the Mac's own builder writes (`Scripts/synthetic-check.sh`),
/// read as the phone reads it. Skips without one.
final class SyntheticSnapshotTests: XCTestCase {
    private func snapshot() throws -> UsageSnapshot {
        guard let path = ProcessInfo.processInfo.environment["CNL_SYNTHETIC_SNAPSHOT"],
              FileManager.default.fileExists(atPath: path) else {
            throw XCTSkip("no synthetic snapshot")
        }
        return try JSONDecoder().decode(UsageSnapshot.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    func testThePhoneReadsWhatTheMacSendsAndEveryProviderHasAReading() throws {
        let snapshot = try snapshot()
        XCTAssertGreaterThanOrEqual(snapshot.providers.count, 2)
        let activity = snapshot.activityContent()
        XCTAssertEqual(activity.rings.count, snapshot.providers.count)
        for ring in activity.rings {
            // A percentage, or the Mac's own text: never the dash.
            XCTAssertNotEqual(ring.liveReading(snapshot.settings).headline, "—", ring.id)
        }
    }
}
