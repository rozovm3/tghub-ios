import TelegramCore
import XCTest

final class TGHubSyncTests: XCTestCase {
    func testSelfTest() {
        #if DEBUG
        XCTAssertEqual(tghubSyncSelfTest(), [])
        #else
        XCTFail("The self-test is only in a debug build")
        #endif
    }
}
