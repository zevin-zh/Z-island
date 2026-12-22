import XCTest
@testable import Z_island

/// 暂存架持久化的行为测试。
///
/// 只使用临时目录里的 `items.json`，不碰真实暂存架；覆盖旧格式兼容、
/// 防抖合并和相同内容不重复写盘。
@MainActor
final class ShelfPersistenceTests: XCTestCase {

    private func makeTemporaryFileURL() throws -> (directory: URL, fileURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollShelfTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("items.json"))
    }

    func testLegacyCachedIconDataDecodesButIsNotPersisted() throws {
        let legacyJSON = """
        [
          {
            "id": "0F0E0D0C-0B0A-0908-0706-050403020100",
            "kind": { "type": "text", "value": "hello" },
            "isTemporary": false,
            "cachedDisplayName": "Hello",
            "cachedIconData": "YWJjZGVm",
            "cachedPath": null
          }
        ]
        """

        let items = try JSONDecoder().decode([ShelfItem].self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].displayName, "hello")
        XCTAssertEqual(items[0].cachedDisplayName, "Hello")

        let encoded = try JSONEncoder().encode(items)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        XCTAssertNil(json[0]["cachedIconData"])
        XCTAssertEqual(json[0]["cachedDisplayName"] as? String, "Hello")
    }

    private func waitUntil(
        timeout: TimeInterval = 5,
        _ condition: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("等待条件超时")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testRapidSavesCoalesceToLatestSnapshot() async throws {
        let (directory, fileURL) = try makeTemporaryFileURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let service = ShelfPersistenceService(fileURL: fileURL, debounceInterval: 1.0)
        let first = ShelfItem(kind: .text(string: "first"))
        let second = ShelfItem(kind: .text(string: "second"))

        service.save([first])
        service.save([second])

        XCTAssertTrue(service.load().isEmpty, "防抖窗口内不应已经落盘")

        try await waitUntil {
            service.load().map(\.displayName) == ["second"]
        }
    }

    func testIdenticalSnapshotSkipsWrite() async throws {
        let (directory, fileURL) = try makeTemporaryFileURL()
        defer { try? FileManager.default.removeItem(at: directory) }

        let service = ShelfPersistenceService(fileURL: fileURL, debounceInterval: 0.05)
        let item = ShelfItem(kind: .text(string: "same"))
        service.save([item])
        try await waitUntil {
            service.load().map(\.displayName) == ["same"]
        }

        let oldDate = Date(timeIntervalSince1970: 978_307_200) // 2001-01-01
        try FileManager.default.setAttributes(
            [.modificationDate: oldDate],
            ofItemAtPath: fileURL.path
        )

        service.save([item])
        service.flush()

        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let modificationDate = try XCTUnwrap(attributes[.modificationDate] as? Date)
        XCTAssertEqual(
            modificationDate.timeIntervalSince1970,
            oldDate.timeIntervalSince1970,
            accuracy: 1.0,
            "内容没变时不应重写 items.json"
        )
    }
}
