import Foundation
import CryptoKit

// A worker shipped beside the application, which the platforms left out
// below cannot have: they may not start a program at all, so there is no
// Process to start one with.  They compile the worker in instead - see
// Vero.init(compiledInWorker:).
#if !os(iOS) && !os(tvOS) && !os(watchOS) && !os(visionOS)

// Everything here starts a worker that was shipped beside the application,
// which the platforms below cannot do: there is no Process to start one with,
// because an application may not start a program at all.  They compile the
// worker in instead - see Vero.init(compiledInWorker:).
#if !os(iOS) && !os(tvOS) && !os(watchOS) && !os(visionOS)

/// Where the worker actually runs from.
///
/// An application ships its worker inside its own bundle, which is read-only
/// and signed - so a worker that updates itself cannot live there. It has to
/// be copied somewhere writable first, and then two things are replacing the
/// same file: the application, when it ships a newer one, and the worker
/// itself, when it downloads one.
///
/// Getting that wrong is expensive and quiet, so it is here rather than in
/// every application:
///
/// * **Compare versions, not contents.** A self-updated worker always differs
///   from the bundled one. Copying whenever they differ means the application
///   copies its older worker over the newer one, the worker downloads the
///   newer one again, and that repeats on every launch - tens of megabytes at
///   a time, with nothing reporting it.
/// * **Compare them numerically.** As strings, `0.10.0` sorts below `0.9.9`,
///   which strands clients exactly when releases start accumulating.
/// * **A universal binary is not a thin one.** `lipo` output begins
///   `ca fe ba be`, which reads as `0xbebafeca` on a little-endian Mac. Check
///   only the big-endian spelling and the application rejects the worker it
///   was built with.
///
/// The worker must answer `-version`, which `vero.WorkerOptions` provides.
public struct VeroWorkerBundle {

    /// The worker's filename inside the application bundle.
    public let bundledName: String

    /// Directory under Application Support to run it from, e.g. "calmdocs/bin".
    public let directoryName: String

    /// The folder for VERO_PROFILE's copy of the app, when it is set, as Go's
    /// kit/profile has it: "MyApp/bin" becomes "MyApp-demo/bin", so that a
    /// test never runs or replaces the worker of the copy in use.
    static func forProfile(_ directoryName: String) -> String {
        let profile = ProcessInfo.processInfo.environment["VERO_PROFILE"] ?? ""
        guard !profile.isEmpty,
              profile.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return directoryName
        }
        var parts = directoryName.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        parts[0] += "-" + profile
        return parts.joined(separator: "/")
    }

    /// Names left behind by an earlier scheme, removed on preparation.
    /// Superseded per-architecture copies, typically.
    public var supersededNames: [String]

    /// In a debug build, always take the worker from the bundle.
    ///
    /// Rebuilding a worker without bumping its version leaves the on-disk copy
    /// in place - correctly, since it is the same version - so the change
    /// under test never runs and nothing says why. Automatic rather than a
    /// flag somebody has to remember.
    public var useBundleInDebugBuilds: Bool

    /// When the bundled worker replaces the one on disk.
    public enum Replace: Sendable {
        /// When the bundled one is newer, so that a downgrade never drags a
        /// client backwards.
        case whenNewer
        /// Whenever the two differ, whatever their versions, for an app
        /// whose worker always ships with it: a worker that is not the
        /// bundled one is then never the right one to run, even when an
        /// unstamped local build reports an older version.
        case whenDifferent
    }

    public var replace: Replace

    public init(
        bundledName: String,
        directoryName: String,
        supersededNames: [String] = [],
        useBundleInDebugBuilds: Bool = true,
        replace: Replace = .whenNewer
    ) {
        self.bundledName = bundledName
        self.directoryName = VeroWorkerBundle.forProfile(directoryName)
        self.supersededNames = supersededNames
        self.useBundleInDebugBuilds = useBundleInDebugBuilds
        self.replace = replace
    }

    // MARK: - Preparing

    /// Returns a worker ready to launch, copying it out of the bundle if the
    /// copy on disk is missing, unusable, or older.
    ///
    /// A sandboxed app runs the bundled worker where it is: the sandbox lets
    /// it start a program inside its own bundle, signed as its helper, as
    /// vero-repo signs it, but not one it has written to its container.
    @discardableResult
    public func prepare() throws -> URL {
        let bundled = try bundledURL()
        if VeroWorkerBundle.sandboxed {
            log("sandboxed: running the bundled worker where it is")
            return bundled
        }
        let writable = try writableURL()

        try removeSuperseded(besides: writable)
        try place(bundled: bundled, writable: writable, useBundle: shouldUseBundle)
        return writable
    }

    /// Copies the bundled worker to writable when it should replace what is
    /// there. Apart from prepare() so that the tests can give it folders of
    /// their own and say whether this is a debug build.
    func place(bundled: URL, writable: URL, useBundle: Bool) throws {
        if useBundle || shouldReplace(bundled: bundled, writable: writable) {
            try copy(from: bundled, to: writable)
        } else {
            log("using the worker already on disk: \(writable.path)")
        }
    }

    /// Replaces the on-disk worker with the bundled one unconditionally.
    ///
    /// For when a worker crashes repeatedly on startup: the supervisor can
    /// restart a worker that died, but not notice that the file itself is the
    /// problem - a bad self-update, or a truncated download.
    @discardableResult
    public func restoreFromBundle() throws -> URL {
        let bundled = try bundledURL()
        let writable = try writableURL()
        try copy(from: bundled, to: writable)
        return writable
    }

    /// Whether this app runs in the App Sandbox, which sets this for it.
    public static var sandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// The version the bundled worker reports, or nil if it cannot say.
    public func bundledVersion() -> String? {
        guard let url = try? bundledURL() else { return nil }
        return VeroWorkerBundle.version(of: url)
    }

    // MARK: - Locations

    private func bundledURL() throws -> URL {
        // On a macOS older than the current Go builds for, the second worker
        // that vero ship builds with an older Go, where the app has one.
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 13,
           let url = Bundle.main.url(forResource: bundledName + "-macos12", withExtension: nil) {
            return url
        }
        if let url = Bundle.main.url(forResource: bundledName, withExtension: nil) {
            return url
        }
        // Not inside an application bundle: a SwiftPM executable, or a
        // command-line build during development. Look beside the executable,
        // which is where a build puts it.
        if let exe = Bundle.main.executableURL?.deletingLastPathComponent() {
            let beside = exe.appendingPathComponent(bundledName)
            if FileManager.default.fileExists(atPath: beside.path) { return beside }
        }
        throw VeroWorkerBundleError.notInBundle(bundledName)
    }

    private func writableURL() throws -> URL {
        guard let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            throw VeroWorkerBundleError.noApplicationSupport
        }
        let dir = support.appendingPathComponent(directoryName)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            throw VeroWorkerBundleError.cannotCreateDirectory(dir.path, error)
        }
        return dir.appendingPathComponent(bundledName)
    }

    private func removeSuperseded(besides keep: URL) throws {
        let dir = keep.deletingLastPathComponent()
        for name in supersededNames where name != bundledName {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
                log("removed superseded worker: \(name)")
            }
        }
    }

    // MARK: - The decision

    private var shouldUseBundle: Bool {
        #if DEBUG
        if useBundleInDebugBuilds {
            log("debug build: using the worker from the bundle regardless of version")
            return true
        }
        return false
        #else
        return false
        #endif
    }

    /// Whether the bundled worker should replace the one on disk.
    ///
    /// The two workers are tens of megabytes each, and reading and hashing
    /// both took 60 ms warm and 115 ms cold at every launch, before the
    /// worker could start. So the decision is kept in a record beside the
    /// copy (see ``CopyRecord``), and a launch at which neither file has
    /// changed since then reuses it after a few calls to stat, reading
    /// neither file.
    ///
    /// Size and times are enough here, rather than a hash, for these
    /// reasons:
    ///
    /// * The bundled worker is inside the signed application. An update
    ///   replaces the bundle, which gives the worker a new inode and almost
    ///   always a new size or modification time, and any change at all
    ///   means that the record no longer matches and the files are
    ///   compared again.
    /// * The copy is in a folder that only this app writes. Its record holds
    ///   its inode and its status-change time as well as its size and
    ///   modification time. Replacing the file changes its inode, and
    ///   writing to it or setting its times changes its status-change time,
    ///   which only the kernel sets: a program that is not root cannot put
    ///   it back. So a copy that was changed in place, by a self-update, a
    ///   damaged disk or anything else, never matches its record.
    /// * The record is written only after a copy that succeeded, or after
    ///   the files were compared in full, and it is removed before the copy
    ///   is touched. A copy that was interrupted leaves no record, and the
    ///   next launch compares in full.
    ///
    /// Anything that can rewrite the record can rewrite the copy in the same
    /// folder as well, so the record adds no way in. Code signing, not this
    /// check, answers whether a worker is hostile.
    private func shouldReplace(bundled: URL, writable: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: writable.path) {
            log("no worker on disk yet")
            return true
        }
        if !VeroWorkerBundle.isUsable(writable) {
            log("the worker on disk is unusable, replacing it")
            return true
        }

        let record = CopyRecord.read(for: writable)
        let bundledNow = CopyRecord.Stamp(of: bundled, withChangeTime: false)
        let copyNow = CopyRecord.Stamp(of: writable, withChangeTime: true)
        let bundleUnchanged = record != nil && bundledNow != nil && record?.bundled == bundledNow
        let copyUnchanged = record != nil && copyNow != nil && record?.copy == copyNow

        if let record, bundleUnchanged, copyUnchanged {
            // Neither file has changed since the last decision, which
            // therefore still holds.
            if record.same || replace == .whenNewer { return false }
            log("the worker on disk differs from the bundled one, replacing it")
            return true
        }
        if record != nil, !bundleUnchanged, replace == .whenDifferent {
            // A new bundle, which is a new app. Copying costs less than
            // reading both files to find out whether the copy could stay.
            log("the bundled worker has changed since it was copied, replacing the one on disk")
            return true
        }

        // No record, or the copy has changed while the bundle has not: look
        // at the contents. The bundled worker's hash is in the record when
        // it was worked out before, and the bundle has not changed since.
        let bundledHash = bundleUnchanged ? (record?.bundledHash ?? sha256(bundled)) : sha256(bundled)
        let writableHash = sha256(writable)
        let differs = bundledHash == nil || bundledHash != writableHash
        if !differs {
            remember(bundled: bundledNow, copy: copyNow, same: true, bundledHash: bundledHash, at: writable)
            return false
        }
        if replace == .whenDifferent {
            log("the worker on disk differs from the bundled one, replacing it")
            return true
        }

        let onDisk = VeroWorkerBundle.version(of: writable)
        let inBundle = VeroWorkerBundle.version(of: bundled)

        switch (onDisk, inBundle) {
        case (nil, nil):
            // Neither can say, so there is no version to compare. Content
            // equality, found above to be false, decides, which is right
            // while neither can describe itself.
            log("neither worker reports a version and they differ")
            return true

        case (nil, _):
            // On disk predates -version and the bundled one does not, so the
            // bundle is newer by definition.
            log("the worker on disk predates -version")
            return true

        case (_, nil):
            // The reverse: on disk can answer and the bundled one cannot, so
            // on disk is the newer. Keeping it stops a downgrade dragging a
            // client backwards.
            log("the bundled worker predates -version, keeping the one on disk")
            remember(bundled: bundledNow, copy: copyNow, same: false, bundledHash: bundledHash, at: writable)
            return false

        case let (disk?, bundle?):
            if VeroWorkerBundle.compare(bundle, disk) == .orderedDescending {
                log("bundled worker \(bundle) is newer than \(disk) on disk")
                return true
            }
            // Kept, although it is not the bundled one: said plainly, since
            // an app beside an older worker lacks whatever is newer.
            log("keeping the worker on disk (\(disk)), which differs from the bundled one (\(bundle)); replace: .whenDifferent would replace it")
            remember(bundled: bundledNow, copy: copyNow, same: false, bundledHash: bundledHash, at: writable)
            return false
        }
    }

    private func copy(from bundled: URL, to writable: URL) throws {
        // The record goes first, so that a copy that is interrupted is never
        // taken for a complete one.
        CopyRecord.remove(for: writable)
        if FileManager.default.fileExists(atPath: writable.path) {
            // Why it is being replaced was logged by whatever decided to.
            try? FileManager.default.removeItem(at: writable)
        }
        // Taken before the copy, so that a bundle replaced while it is copied
        // does not match the record afterwards.
        let bundledStamp = CopyRecord.Stamp(of: bundled, withChangeTime: false)
        do {
            try FileManager.default.copyItem(at: bundled, to: writable)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: writable.path)
        } catch {
            throw VeroWorkerBundleError.copyFailed(error)
        }
        guard VeroWorkerBundle.isUsable(writable) else {
            try? FileManager.default.removeItem(at: writable)
            throw VeroWorkerBundleError.copiedWorkerIsUnusable(writable.path)
        }
        remember(bundled: bundledStamp,
                 copy: CopyRecord.Stamp(of: writable, withChangeTime: true),
                 same: true, bundledHash: nil, at: writable)
        log("copied the worker from the bundle to \(writable.path)")
    }

    /// Writes the record of a decision about these two files. Without a
    /// stamp of each there is nothing to write, and the next launch compares
    /// them in full.
    private func remember(bundled: CopyRecord.Stamp?, copy: CopyRecord.Stamp?,
                          same: Bool, bundledHash: String?, at writable: URL) {
        guard let bundled, let copy else { return }
        CopyRecord(bundled: bundled, copy: copy, same: same, bundledHash: bundledHash)
            .write(for: writable)
    }

    /// The file's SHA-256, read a megabyte at a time rather than whole.
    func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            // nil, or empty, at the end of the file.
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func log(_ message: String) { print("vero: \(message)") }
}

// MARK: - The record of the copy

/// What was decided about the copy on disk, and the two files about which
/// it was decided, kept in a small file beside the copy.
///
/// When both files still have the stamps recorded here, the decision still
/// holds, and the launch reads neither file. shouldReplace says why stamps
/// are enough.
struct CopyRecord: Codable, Equatable {

    /// What stat says about a file: enough to tell that it has been
    /// replaced or changed, without reading it.
    struct Stamp: Codable, Equatable {
        var inode: UInt64
        var size: Int64
        /// The modification time, in nanoseconds since 1970.
        var modified: Int64
        /// The status-change time, in nanoseconds since 1970, which only the
        /// kernel sets. Zero for the bundled worker, whose bundle is replaced
        /// whole by an update and checked by code signing.
        var changed: Int64

        init(inode: UInt64, size: Int64, modified: Int64, changed: Int64) {
            self.inode = inode
            self.size = size
            self.modified = modified
            self.changed = changed
        }

        init?(of url: URL, withChangeTime: Bool) {
            var st = stat()
            guard stat(url.path, &st) == 0 else { return nil }
            inode = UInt64(st.st_ino)
            size = Int64(st.st_size)
            modified = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            changed = withChangeTime
                ? Int64(st.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(st.st_ctimespec.tv_nsec)
                : 0
        }
    }

    var bundled: Stamp
    var copy: Stamp
    /// Whether the copy is the same as the bundled worker. False only when
    /// replace: .whenNewer kept a copy that differs, such as one that
    /// updated itself.
    var same: Bool
    /// The bundled worker's SHA-256, when it was worked out, so that a copy
    /// that changes later is compared without reading the bundle again.
    var bundledHash: String?

    static func url(for writable: URL) -> URL {
        writable.deletingLastPathComponent()
            .appendingPathComponent(writable.lastPathComponent + ".copied.json")
    }

    static func read(for writable: URL) -> CopyRecord? {
        guard let data = try? Data(contentsOf: url(for: writable)) else { return nil }
        return try? JSONDecoder().decode(CopyRecord.self, from: data)
    }

    /// Written whole or not at all, so that a record is never half there.
    func write(for writable: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: CopyRecord.url(for: writable), options: .atomic)
    }

    static func remove(for writable: URL) {
        try? FileManager.default.removeItem(at: url(for: writable))
    }
}

// MARK: - Checks, usable on their own

extension VeroWorkerBundle {

    /// Whether a file looks like something that can be executed.
    ///
    /// Cheap checks only: this catches a truncated download or an HTML error
    /// page saved over the worker, not a hostile binary. Code signing is what
    /// answers that question.
    public static func isUsable(_ url: URL) -> Bool {
        let path = url.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path), fm.isReadableFile(atPath: path) else { return false }

        if let size = (try? fm.attributesOfItem(atPath: path))?[.size] as? UInt64, size < 1024 {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }

        // Compared against a UInt32 loaded in host byte order, so each constant
        // is how the header actually reads on a little-endian Mac - not the
        // name it has in mach-o/loader.h. A universal binary begins
        // ca fe ba be, which loads as 0xbebafeca: list only the big-endian
        // spelling and lipo output is rejected.
        let magic = head.withUnsafeBytes { $0.load(as: UInt32.self) }
        let valid: Set<UInt32> = [
            0xfeedface, 0xfeedfacf,   // thin, 32 and 64 bit
            0xcefaedfe, 0xcffaedfe,   // thin, byte-swapped
            0xcafebabe, 0xbebafeca,   // universal
            0xcafebabf, 0xbfbafeca,   // universal, 64 bit
        ]
        return valid.contains(magic)
    }

    /// Asks a worker what version it is, or nil if it cannot say.
    ///
    /// A worker older than the `-version` flag exits non-zero with "flag
    /// provided but not defined", which is itself the answer: it predates
    /// versioning, so it is older than anything that can reply.
    public static func version(of url: URL) -> String? {
        let process = Process()
        process.executableURL = url
        process.arguments = ["-version"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()      // discard the usage text

        do { try process.run() } catch { return nil }

        // It exits in milliseconds. Do not wait forever on one that ignores
        // the flag and starts up instead.
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }

        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    /// Compares dotted versions numerically, so 0.10.0 is newer than 0.9.9.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let lhs = a.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let rhs = b.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }
}

public enum VeroWorkerBundleError: Error, LocalizedError {
    case notInBundle(String)
    case noApplicationSupport
    case cannotCreateDirectory(String, Error)
    case copyFailed(Error)
    case copiedWorkerIsUnusable(String)

    public var errorDescription: String? {
        switch self {
        case .notInBundle(let name):
            return "no worker named \(name) in the application bundle"
        case .noApplicationSupport:
            return "cannot find Application Support"
        case .cannotCreateDirectory(let path, let error):
            return "cannot create \(path): \(error.localizedDescription)"
        case .copyFailed(let error):
            return "cannot copy the worker out of the bundle: \(error.localizedDescription)"
        case .copiedWorkerIsUnusable(let path):
            return "the worker copied to \(path) does not look executable"
        }
    }
}

#endif

#endif
