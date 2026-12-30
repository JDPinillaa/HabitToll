import XCTest
@testable import Blocker

final class HostsFileEditorTests: XCTestCase {
    private let editor = HostsFileEditor()

    private let baseHosts = """
    ##
    # Host Database
    ##
    127.0.0.1\tlocalhost
    255.255.255.255\tbroadcasthost
    ::1             localhost
    192.168.1.50\tmy-dev-box.internal
    """

    func testApplyingBlockAppendsManagedBlockAndPreservesExternalLines() throws {
        let updated = try editor.applyingBlock(
            to: baseHosts + "\n",
            domains: ["instagram.com", "www.instagram.com"]
        )

        XCTAssertTrue(updated.hasPrefix(baseHosts + "\n"))
        XCTAssertTrue(updated.contains(HostsFileEditor.startMarker))
        XCTAssertTrue(updated.contains("0.0.0.0 instagram.com"))
        XCTAssertTrue(updated.contains(":: instagram.com"))
        XCTAssertTrue(updated.contains("0.0.0.0 www.instagram.com"))
        XCTAssertTrue(updated.contains(":: www.instagram.com"))
        XCTAssertTrue(updated.contains(HostsFileEditor.endMarker))
        XCTAssertTrue(try editor.containsBlock(in: updated))
    }

    func testApplyingBlockReplacesExistingBlockInPlacePreservingSurroundingLines() throws {
        let initial = """
        127.0.0.1\tlocalhost
        # HABIT-TOLL START
        0.0.0.0 old.example.com
        :: old.example.com
        # HABIT-TOLL END
        192.168.1.50\tcustom.internal
        """

        let updated = try editor.applyingBlock(to: initial + "\n", domains: ["instagram.com"])

        XCTAssertTrue(updated.contains("127.0.0.1\tlocalhost"))
        XCTAssertTrue(updated.contains("192.168.1.50\tcustom.internal"))
        XCTAssertFalse(updated.contains("old.example.com"))
        XCTAssertTrue(updated.contains("0.0.0.0 instagram.com"))
        XCTAssertTrue(updated.contains(":: instagram.com"))
        XCTAssertEqual(updated.components(separatedBy: HostsFileEditor.startMarker).count - 1, 1)
        XCTAssertEqual(updated.components(separatedBy: HostsFileEditor.endMarker).count - 1, 1)
    }

    func testApplyingBlockIsIdempotentForSameDomains() throws {
        let first = try editor.applyingBlock(to: baseHosts + "\n", domains: ["instagram.com"])
        let second = try editor.applyingBlock(to: first, domains: ["instagram.com"])

        XCTAssertEqual(first, second)
    }

    func testRemovingBlockRestoresOriginalExternalContent() throws {
        let blocked = try editor.applyingBlock(to: baseHosts + "\n", domains: ["instagram.com"])
        let restored = try editor.removingBlock(from: blocked)

        XCTAssertEqual(restored, baseHosts + "\n")
        XCTAssertFalse(try editor.containsBlock(in: restored))
    }

    func testRemovingBlockWhenAbsentIsNoOp() throws {
        let input = baseHosts + "\n"
        let output = try editor.removingBlock(from: input)

        XCTAssertEqual(output, input)
    }

    func testMalformedMarkersFailClosedWithError() {
        let malformedInputs = [
            "127.0.0.1 localhost\n# HABIT-TOLL START\n0.0.0.0 instagram.com\n",
            "127.0.0.1 localhost\n# HABIT-TOLL END\n",
            "# HABIT-TOLL END\n# HABIT-TOLL START\n",
            "# HABIT-TOLL START\n# HABIT-TOLL END\n# HABIT-TOLL START\n# HABIT-TOLL END\n"
        ]

        for input in malformedInputs {
            XCTAssertThrowsError(try editor.applyingBlock(to: input, domains: ["instagram.com"])) { error in
                guard case BlockerError.malformedBlockMarkers = error else {
                    XCTFail("Expected malformedBlockMarkers, got \(error)")
                    return
                }
            }
            XCTAssertThrowsError(try editor.removingBlock(from: input)) { error in
                guard case BlockerError.malformedBlockMarkers = error else {
                    XCTFail("Expected malformedBlockMarkers, got \(error)")
                    return
                }
            }
        }
    }

    func testApplyingBlockRejectsInvalidOrEmptyDomains() {
        XCTAssertThrowsError(try editor.applyingBlock(to: baseHosts, domains: []))
        XCTAssertThrowsError(try editor.applyingBlock(to: baseHosts, domains: ["bad domain"]))
    }

    func testCRLFHostsFileAppliesReplacesRemovesAndDetectsMalformedMarkers() throws {
        let crlfBase = "127.0.0.1\tlocalhost\r\n192.168.1.50\tcustom.internal\r\n"
        let crlfWithBlock =
            "127.0.0.1\tlocalhost\r\n" +
            "# HABIT-TOLL START\r\n" +
            "0.0.0.0 old.example.com\r\n" +
            ":: old.example.com\r\n" +
            "# HABIT-TOLL END\r\n" +
            "192.168.1.50\tcustom.internal\r\n"

        XCTAssertTrue(try editor.containsBlock(in: crlfWithBlock))

        let replaced = try editor.applyingBlock(to: crlfWithBlock, domains: ["instagram.com"])
        XCTAssertFalse(replaced.contains("old.example.com"))
        XCTAssertTrue(replaced.contains("# HABIT-TOLL START\r\n"))
        XCTAssertTrue(replaced.contains("0.0.0.0 instagram.com\r\n"))
        XCTAssertTrue(replaced.contains(":: instagram.com\r\n"))
        XCTAssertTrue(replaced.contains("# HABIT-TOLL END\r\n"))
        XCTAssertEqual(replaced.components(separatedBy: HostsFileEditor.startMarker).count - 1, 1)
        XCTAssertEqual(replaced.components(separatedBy: HostsFileEditor.endMarker).count - 1, 1)
        // Verify no bare LF (every \n is preceded by \r)
        let scalars = Array(replaced.unicodeScalars)
        for index in scalars.indices where scalars[index] == "\n" {
            XCTAssertTrue(index > 0 && scalars[index - 1] == "\r", "Found bare LF in CRLF hosts output")
        }

        let removed = try editor.removingBlock(from: crlfWithBlock)
        XCTAssertEqual(removed, crlfBase)
        XCTAssertFalse(try editor.containsBlock(in: removed))

        let malformedCRLF = "127.0.0.1\tlocalhost\r\n# HABIT-TOLL START\r\n0.0.0.0 instagram.com\r\n"
        XCTAssertThrowsError(try editor.applyingBlock(to: malformedCRLF, domains: ["instagram.com"])) { error in
            guard case BlockerError.malformedBlockMarkers = error else {
                XCTFail("Expected malformedBlockMarkers for malformed CRLF input, got \(error)")
                return
            }
        }
        XCTAssertThrowsError(try editor.removingBlock(from: malformedCRLF)) { error in
            guard case BlockerError.malformedBlockMarkers = error else {
                XCTFail("Expected malformedBlockMarkers for malformed CRLF input, got \(error)")
                return
            }
        }
    }
}
