import XCTest
@testable import Z_island

/// 蓝牙监听模式相关纯逻辑的测试：日志行解析与 nil-name 通知过滤。
///
/// 两段都是给 `log stream` 与全局 distributed notification 做粗筛的热路径，
/// 筛错会直接让 HUD 失效或误报，所以单独钉住行为。
final class ListeningModeLogParsingTests: XCTestCase {

    // MARK: - 日志行解析

    func testModeChangeLineAcceptsLsnM() {
        let line = "2026-01-01 12:00:00 audioaccessoryd[123]: LsnM set to 2 for AA:BB:CC:DD:EE:FF"
        XCTAssertTrue(AirPodsListeningModeLogParsing.isModeChangeLine(line))
    }

    func testModeChangeLineIsCaseInsensitive() {
        XCTAssertTrue(AirPodsListeningModeLogParsing.isModeChangeLine("noiseControlMode=1"))
        XCTAssertTrue(AirPodsListeningModeLogParsing.isModeChangeLine("ACTIVE NOISE CONTROL changed"))
    }

    func testCapabilityLinesAreRejectedEvenWithModeToken() {
        XCTAssertFalse(AirPodsListeningModeLogParsing.isModeChangeLine("noiseControlMode supported: 1"))
        XCTAssertFalse(AirPodsListeningModeLogParsing.isModeChangeLine("LsnM capabilities: 3"))
        XCTAssertFalse(AirPodsListeningModeLogParsing.isModeChangeLine("supported listening modes: 2"))
    }

    func testUnrelatedLineIsRejected() {
        XCTAssertFalse(AirPodsListeningModeLogParsing.isModeChangeLine("bluetoothd: connection established"))
    }

    func testExtractBluetoothAddress() {
        let line = "LsnM changed for AA:BB:CC:DD:EE:FF on audioaccessoryd"
        XCTAssertEqual(AirPodsListeningModeLogParsing.extractBluetoothAddress(from: line), "AA:BB:CC:DD:EE:FF")
    }

    func testExtractBluetoothAddressWithDashesAndLowercase() {
        let line = "LsnM changed for aa-bb-cc-dd-ee-ff"
        XCTAssertEqual(AirPodsListeningModeLogParsing.extractBluetoothAddress(from: line), "aa-bb-cc-dd-ee-ff")
    }

    func testExtractBluetoothAddressReturnsNilWhenAbsent() {
        XCTAssertNil(AirPodsListeningModeLogParsing.extractBluetoothAddress(from: "LsnM changed"))
    }

    // MARK: - nil-name 通知过滤

    func testSpecificSettingsNotificationNameMatches() {
        XCTAssertTrue(ListeningModeNotificationFilter.matches(
            name: "com.apple.controlcenter.airpodspro.settingschanged",
            userInfo: nil
        ))
        XCTAssertTrue(ListeningModeNotificationFilter.matches(
            name: "com.apple.AudioAccessory.prefsChanged",
            userInfo: [:]
        ))
    }

    func testPayloadTokenMatchesWithoutNameMatch() {
        let userInfo: [AnyHashable: Any] = ["someKey": "listeningModeChanged"]
        XCTAssertTrue(ListeningModeNotificationFilter.matches(
            name: "com.example.unrelated",
            userInfo: userInfo
        ))
    }

    func testPayloadMatchIsCaseInsensitive() {
        let userInfo: [AnyHashable: Any] = ["k": "TRANSPARENCY enabled"]
        XCTAssertTrue(ListeningModeNotificationFilter.matches(
            name: "com.example.unrelated",
            userInfo: userInfo
        ))
    }

    func testUnrelatedNotificationIsRejected() {
        let userInfo: [AnyHashable: Any] = ["foo": "bar", "baz": 42]
        XCTAssertFalse(ListeningModeNotificationFilter.matches(
            name: "com.example.unrelated",
            userInfo: userInfo
        ))
        XCTAssertFalse(ListeningModeNotificationFilter.matches(
            name: "com.example.unrelated",
            userInfo: nil
        ))
        XCTAssertFalse(ListeningModeNotificationFilter.matches(
            name: "com.example.unrelated",
            userInfo: [:]
        ))
    }
}
