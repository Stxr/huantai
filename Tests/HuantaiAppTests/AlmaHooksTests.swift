import Foundation
import XCTest

@testable import HuantaiApp

final class AlmaHooksTests: XCTestCase {
    func testRegistrationPreservesOtherCommandsAndRejectsBrokenFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("hooks.json")
        let manager = AlmaHooks(
            home: root.appendingPathComponent("a'b"), file: file, cli: URL(fileURLWithPath: "/usr/bin/true"))
        let original = Data(
            #"{"extra":1,"hooks":{"thread.created":[{"hooks":[{"command":"echo hello"}]}],"other":[]}}"#.utf8)
        try original.write(to: file)
        try manager.sync(enabled: true)
        let installed = try Data(contentsOf: file)
        XCTAssertEqual(
            String(decoding: installed, as: UTF8.self).components(separatedBy: "# huantai-alma-v1").count - 1,
            8)
        try manager.sync(enabled: true)
        XCTAssertEqual(try Data(contentsOf: file), installed)
        try manager.sync(enabled: false)
        let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
        XCTAssertEqual(restored, try JSONSerialization.jsonObject(with: original) as? NSDictionary)
        try Data([123]).write(to: file)
        XCTAssertThrowsError(try manager.sync(enabled: true))
        XCTAssertEqual(try Data(contentsOf: file), Data([123]))
    }
}
