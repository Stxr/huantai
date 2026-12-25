import Foundation
import XCTest

@testable import HuantaiApp

final class AlmaActivityWatcherTests: XCTestCase {
    func testRepeatedAtomicReplacement() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("sessions.json")
        let queue = DispatchQueue(label: "test.alma-watcher")
        let ready = expectation(description: "watcher attached")
        let first = expectation(description: "first write")
        let second = expectation(description: "replacement")
        var last = -1
        let watcher = AlmaActivityWatcher(directory: directory, queue: queue) {
            let value = Int((try? String(contentsOf: file, encoding: .utf8)) ?? "0") ?? 0
            if value > last {
                last = value
                [ready, first, second][value].fulfill()
            }
        }
        try withExtendedLifetime(watcher) {
            wait(for: [ready], timeout: 3)
            try Data("1".utf8).write(to: file, options: .atomic)
            wait(for: [first], timeout: 3)
            try Data("2".utf8).write(to: file, options: .atomic)
            wait(for: [second], timeout: 3)
        }
    }
}
