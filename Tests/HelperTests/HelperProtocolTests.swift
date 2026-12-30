import Blocker
import Foundation
import XCTest
@testable import HelperCore

final class HelperProtocolTests: XCTestCase {
    private let codec = HelperFrameCodec()

    func testRequestAndResponseFrameRoundTrip() throws {
        let request = HelperRequest(operation: .block(domains: ["instagram.com", "www.instagram.com"]))
        let encodedRequest = try codec.encode(request)
        let decodedRequest = try codec.decode(HelperRequest.self, from: encodedRequest)
        XCTAssertEqual(decodedRequest, request)

        let okResponse = HelperResponse.ok
        let encodedOk = try codec.encode(okResponse)
        XCTAssertEqual(try codec.decode(HelperResponse.self, from: encodedOk), okResponse)

        let errorResponse = HelperResponse.error(code: .unauthorized, message: "Denied")
        let encodedError = try codec.encode(errorResponse)
        XCTAssertEqual(try codec.decode(HelperResponse.self, from: encodedError), errorResponse)
    }

    func testRejectsOversizedAndTruncatedFrames() {
        var oversized = Data([0x00, 0x02, 0x00, 0x00]) // 131072 bytes > 65536
        oversized.append(Data(repeating: 0x20, count: 16))

        XCTAssertThrowsError(try codec.decode(HelperRequest.self, from: oversized)) { error in
            guard case HelperTransportError.frameTooLarge = error else {
                XCTFail("Expected frameTooLarge, got \(error)")
                return
            }
        }

        let truncatedHeader = Data([0x00, 0x01])
        XCTAssertThrowsError(try codec.decode(HelperRequest.self, from: truncatedHeader)) { error in
            guard case HelperTransportError.truncatedFrame = error else {
                XCTFail("Expected truncatedFrame, got \(error)")
                return
            }
        }

        let truncatedBody = Data([0x00, 0x00, 0x00, 0x20, 0x7B])
        XCTAssertThrowsError(try codec.decode(HelperRequest.self, from: truncatedBody)) { error in
            guard case HelperTransportError.truncatedFrame = error else {
                XCTFail("Expected truncatedFrame, got \(error)")
                return
            }
        }
    }

    func testRejectsMalformedAndArbitraryCommandPayloads() {
        let rawPayload = Data(#"{"operation":{"action":"exec","command":"whoami"}}"#.utf8)
        var length = UInt32(rawPayload.count).bigEndian
        var framed = Data(bytes: &length, count: 4)
        framed.append(rawPayload)

        XCTAssertThrowsError(try codec.decode(HelperRequest.self, from: framed))
    }
}
