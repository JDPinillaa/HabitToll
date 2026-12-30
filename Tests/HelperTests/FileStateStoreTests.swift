import Darwin
import Foundation
import XCTest
@testable import HelperCore

final class FileStateStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ht-state-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testReturnsNilWhenFileDoesNotExistAndPersistsRoundTrip() throws {
        let fileURL = tempDir.appendingPathComponent("nested/state.json")
        let store = FileStateStore(fileURL: fileURL)

        XCTAssertNil(try store.load())

        let payload = Data(#"{"hello":"world"}"#.utf8)
        try store.save(payload)
        XCTAssertEqual(try store.load(), payload)
    }

    func testRejectsSymlinkFIFOAndOversizedFiles() throws {
        let targetFile = tempDir.appendingPathComponent("real.json")
        try Data("{}".utf8).write(to: targetFile)
        let symlinkURL = tempDir.appendingPathComponent("symlink.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: targetFile)

        XCTAssertThrowsError(try FileStateStore(fileURL: symlinkURL).load()) { error in
            guard case FileStateStore.StoreError.nonRegularFile = error else {
                XCTFail("Expected nonRegularFile for symlink, got \(error)")
                return
            }
        }

        let fifoURL = tempDir.appendingPathComponent("state.fifo")
        XCTAssertEqual(mkfifo(fifoURL.path, 0o600), 0)
        XCTAssertThrowsError(try FileStateStore(fileURL: fifoURL).load()) { error in
            guard case FileStateStore.StoreError.nonRegularFile = error else {
                XCTFail("Expected nonRegularFile for FIFO, got \(error)")
                return
            }
        }

        let bigFile = tempDir.appendingPathComponent("big.json")
        try Data(repeating: 0x20, count: 128).write(to: bigFile)
        XCTAssertThrowsError(try FileStateStore(fileURL: bigFile, maxBytes: 64).load()) { error in
            guard case FileStateStore.StoreError.fileTooLarge = error else {
                XCTFail("Expected fileTooLarge, got \(error)")
                return
            }
        }
    }
}
