import XCTest
import CryptoKit
@testable import Vero

/// The check that decides whether the bundled worker replaces the copy on
/// disk, against folders of the test's own.
final class VeroWorkerBundleTests: XCTestCase {

    var dir: URL!
    var bundled: URL!
    var writable: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vero-worker-bundle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("bundle"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: dir.appendingPathComponent("bin"), withIntermediateDirectories: true)
        bundled = dir.appendingPathComponent("bundle/test-worker")
        writable = dir.appendingPathComponent("bin/test-worker")
        try fakeWorker(size: 64 * 1024, fill: 1).write(to: bundled)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// A file that isUsable takes for a thin 64-bit Mach-O program.
    func fakeWorker(size: Int, fill: UInt8) -> Data {
        var data = Data([0xcf, 0xfa, 0xed, 0xfe])
        data.append(Data(repeating: fill, count: size - 4))
        return data
    }

    func bundle(_ replace: VeroWorkerBundle.Replace) -> VeroWorkerBundle {
        VeroWorkerBundle(bundledName: "test-worker", directoryName: "unused", replace: replace)
    }

    func inode(_ url: URL) throws -> UInt64 {
        try XCTUnwrap(CopyRecord.Stamp(of: url, withChangeTime: false)).inode
    }

    func record() -> CopyRecord? { CopyRecord.read(for: writable) }

    func testTheFirstLaunchCopiesAndRecords() throws {
        try bundle(.whenDifferent).place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try Data(contentsOf: writable), try Data(contentsOf: bundled))
        let r = try XCTUnwrap(record())
        XCTAssertTrue(r.same)
        XCTAssertEqual(r.copy, CopyRecord.Stamp(of: writable, withChangeTime: true))
    }

    func testAnUnchangedCopyIsKeptWithoutBeingCopiedAgain() throws {
        let b = bundle(.whenDifferent)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        let first = try inode(writable)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try inode(writable), first)
    }

    func testACopyChangedInPlaceWithItsSizeAndTimeKeptIsReplaced() throws {
        let b = bundle(.whenDifferent)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        let before = try FileManager.default.attributesOfItem(atPath: writable.path)

        // Same size, then the modification time put back as it was.
        let handle = try FileHandle(forWritingTo: writable)
        try handle.seek(toOffset: 100)
        handle.write(Data([2, 2, 2, 2]))
        try handle.close()
        try FileManager.default.setAttributes(
            [.modificationDate: before[.modificationDate]!], ofItemAtPath: writable.path)

        try b.place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try Data(contentsOf: writable), try Data(contentsOf: bundled))
    }

    func testANewBundleReplacesTheCopy() throws {
        let b = bundle(.whenDifferent)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        try FileManager.default.removeItem(at: bundled)
        try fakeWorker(size: 64 * 1024, fill: 3).write(to: bundled)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try Data(contentsOf: writable), try Data(contentsOf: bundled))
    }

    func testWithoutARecordAnIdenticalCopyIsKeptAndRecorded() throws {
        // As after moving from a vero that kept no record.
        try FileManager.default.copyItem(at: bundled, to: writable)
        let first = try inode(writable)
        try bundle(.whenDifferent).place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try inode(writable), first)
        let r = try XCTUnwrap(record())
        XCTAssertTrue(r.same)
        XCTAssertNotNil(r.bundledHash)
    }

    func testWithoutARecordADifferentCopyIsReplaced() throws {
        try fakeWorker(size: 64 * 1024, fill: 4).write(to: writable)
        try bundle(.whenDifferent).place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try Data(contentsOf: writable), try Data(contentsOf: bundled))
    }

    func testAnUnusableCopyIsReplacedWhateverTheRecordSays() throws {
        let b = bundle(.whenDifferent)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        try Data("<html>not found</html>".utf8).write(to: writable)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try Data(contentsOf: writable), try Data(contentsOf: bundled))
    }

    func testWhenNewerKeepsADifferentCopyItRecordedAsKept() throws {
        try fakeWorker(size: 64 * 1024, fill: 5).write(to: writable)
        let stamps = CopyRecord(
            bundled: try XCTUnwrap(CopyRecord.Stamp(of: bundled, withChangeTime: false)),
            copy: try XCTUnwrap(CopyRecord.Stamp(of: writable, withChangeTime: true)),
            same: false, bundledHash: nil)
        stamps.write(for: writable)
        let first = try inode(writable)

        try bundle(.whenNewer).place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try inode(writable), first)

        // The same record does not keep it for an app that wants the bundled
        // worker whenever the two differ.
        try bundle(.whenDifferent).place(bundled: bundled, writable: writable, useBundle: false)
        XCTAssertEqual(try Data(contentsOf: writable), try Data(contentsOf: bundled))
    }

    func testADebugBuildAlwaysCopies() throws {
        let b = bundle(.whenDifferent)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        let first = try inode(writable)
        try b.place(bundled: bundled, writable: writable, useBundle: true)
        XCTAssertNotEqual(try inode(writable), first)
    }

    func testTheHashReadInPiecesMatchesTheWholeFile() throws {
        try fakeWorker(size: 3 * (1 << 20) + 17, fill: 6).write(to: bundled)
        let whole = SHA256.hash(data: try Data(contentsOf: bundled))
            .map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(bundle(.whenDifferent).sha256(bundled), whole)
    }

    /// The time that the check takes at a launch with nothing changed, with
    /// workers of 50 MB, before this record and with it. Runs only when
    /// VERO_BENCH is set, as the README's Testing section says.
    func testBenchmarkTheCheckAtLaunch() throws {
        guard ProcessInfo.processInfo.environment["VERO_BENCH"] != nil else {
            throw XCTSkip("set VERO_BENCH=1 to measure the check")
        }
        let size = 50 * 1024 * 1024
        var data = Data([0xcf, 0xfa, 0xed, 0xfe])
        data.append(Data((0..<(size - 4)).map { UInt8(truncatingIfNeeded: $0 &* 2654435761 >> 13) }))
        try data.write(to: bundled)
        let b = bundle(.whenDifferent)
        try b.place(bundled: bundled, writable: writable, useBundle: false)
        let first = try inode(writable)

        func median(_ runs: Int, _ work: () throws -> Void) rethrows -> Double {
            var times: [Double] = []
            for _ in 0..<runs {
                let start = DispatchTime.now().uptimeNanoseconds
                try work()
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            times.sort()
            return times[times.count / 2]
        }

        // What every launch did before: both files read whole and hashed.
        func wholeHash(_ url: URL) throws -> String {
            SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
        let before = try median(15) {
            XCTAssertEqual(try wholeHash(bundled), try wholeHash(writable))
        }
        let after = try median(15) {
            try b.place(bundled: bundled, writable: writable, useBundle: false)
        }
        XCTAssertEqual(try inode(writable), first, "the copy was replaced although nothing changed")
        print(String(format: "vero bench: the check at launch with 50 MB workers, median of 15, warm: before %.2f ms, after %.3f ms", before, after))
    }
}
