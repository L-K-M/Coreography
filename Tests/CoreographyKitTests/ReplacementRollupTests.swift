import Foundation
import XCTest
@testable import CoreographyKit

final class ReplacementRollupTests: XCTestCase {
    func testOneBatch() async throws { try await runScenario(split: false) }
    func testTwoBatches() async throws { try await runScenario(split: true) }

    private func runScenario(split: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func sample(_ value: Double) -> HistorySample {
            HistorySample(metric: .cpu, time: now, value: value, availability: .measured)
        }
        if split {
            try await store.append([sample(30)], now: now)
            try await store.append([sample(35)], now: now)
        } else {
            try await store.append([sample(30), sample(35)], now: now)
        }
        let recent = try await store.samples(.cpu, from: now.addingTimeInterval(-90), to: now)
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent.first?.value, 35)
        for tier in [RollupTier.day, .month] {
            let list = try await store.rollups(.cpu, tier: tier, from: now.addingTimeInterval(-90), to: now)
            let bucket = try XCTUnwrap(list.first)
            XCTAssertEqual(bucket.count, 1)
            XCTAssertEqual(bucket.minimum, 35)
            XCTAssertEqual(bucket.maximum, 35)
            XCTAssertEqual(bucket.mean, 35)
        }
    }

    func testReplaceExtremaAndRemoveLastReading() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let end = now.addingTimeInterval(2)
        func reading(_ offset: Double, _ value: Double?) -> HistorySample {
            HistorySample(metric: .cpu, time: now.addingTimeInterval(offset), value: value,
                          availability: value == nil ? .gap : .measured)
        }
        try await store.append([reading(0, 1), reading(1, 5), reading(2, 9)], now: end)
        try await store.append([reading(0, 6), reading(2, nil)], now: end)
        for tier in [RollupTier.day, .month] {
            let rows = try await store.rollups(.cpu, tier: tier, from: now.addingTimeInterval(-60), to: end)
            XCTAssertEqual(rows.first?.minimum, 5)
            XCTAssertEqual(rows.first?.maximum, 6)
            XCTAssertEqual(rows.first?.mean, 5.5)
            XCTAssertEqual(rows.first?.count, 2)
        }
        try await store.append([reading(0, nil), reading(1, nil)], now: end)
        for tier in [RollupTier.day, .month] {
            let rows = try await store.rollups(.cpu, tier: tier, from: now.addingTimeInterval(-60), to: end)
            XCTAssertTrue(rows.isEmpty)
        }
    }

    func testPartlyExpiredBucketDoesNotLoseItsOldReadings() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HistoryStore(directory: dir)
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let now = start.addingTimeInterval(4)
        await store.setRetention(RetentionPlan(recent: 2, day: 86_400))
        let first = HistorySample(metric: .cpu, time: start, value: 1, availability: .measured)
        let last = HistorySample(metric: .cpu, time: now, value: 9, availability: .measured)
        try await store.append([first, last], now: now)
        do {
            try await store.append([HistorySample(metric: .cpu, time: now, value: 6, availability: .measured)], now: now)
            XCTFail("Cannot reconstruct extrema without the expired raw reading")
        } catch HistoryStoreError.storage { }
        let samples = try await store.samples(.cpu, from: start, to: now)
        XCTAssertEqual(samples.map(\.value), [9])
        for tier in [RollupTier.day, .month] {
            let rows = try await store.rollups(.cpu, tier: tier, from: start.addingTimeInterval(-60), to: now)
            XCTAssertEqual(rows.first?.count, 2)
            XCTAssertEqual(rows.first?.mean, 5)
        }
    }
}
