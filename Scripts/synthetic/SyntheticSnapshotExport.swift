import XCTest
@testable import Codenotch

/// Copied into the Mac app's test target by `Scripts/synthetic-check.sh`, never
/// committed to the fork. It has the Mac's own builder write a Phone Link
/// snapshot for a few typical providers, so the relay and the iPhone app can be
/// tried against what this version of the Mac really sends, not a fixture
/// someone wrote by hand. Does nothing unless `CNL_SYNTHETIC_OUT` names a file.
final class SyntheticSnapshotExport: XCTestCase {
    func testWriteSnapshotForTheRelayAndThePhone() throws {
        guard let out = ProcessInfo.processInfo.environment["CNL_SYNTHETIC_OUT"] else {
            throw XCTSkip("CNL_SYNTHETIC_OUT is not set")
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let claude = ProviderSnapshot(
            id: "claude", displayName: "Claude", glyph: .claude, fidelity: .official, status: .ok,
            windows: [
                .init(id: "session", label: "Current session", usedFraction: 0.42,
                      resetsAt: now.addingTimeInterval(3 * 3600), duration: 5 * 3600),
                .init(id: "weekly", label: "Weekly", usedFraction: 0.61,
                      resetsAt: now.addingTimeInterval(3 * 86_400), duration: 7 * 86_400),
            ])
        // A balance, not a percentage: what DeepSeek reports.
        let balance = ProviderSnapshot(
            id: "deepseek", displayName: "DeepSeek", glyph: .claude, fidelity: .official, status: .ok,
            windows: [.init(id: "balance", label: "Credit balance", usedFraction: nil, remaining: nil, used: 0,
                            usedText: "$12", detail: "$12.34 left", money: nil, resetsAt: nil, duration: nil,
                            bandOverride: .ample, prefersUsedText: true)])
        let snapshot = PhoneLinkSnapshotBuilder.build(
            snapshots: [claude, balance], sessions: [:], disconnected: [], order: [],
            serverName: "Synthetic Mac", serverVersion: "synthetic", now: now)
        let data = try XCTUnwrap(PhoneLinkSnapshotBuilder.encode(snapshot))
        try data.write(to: URL(fileURLWithPath: out))
    }
}
