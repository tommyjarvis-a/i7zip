import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Extended-attribute access, behind a protocol so the propagation walk can be
/// unit-tested with an in-memory implementation.
public protocol ExtendedAttributes: Sendable {
    /// The attribute's value, or nil if it isn't set (or can't be read). Never follows symlinks.
    func value(_ name: String, at path: String) -> Data?
    /// Set the attribute. Never follows symlinks.
    func set(_ name: String, _ value: Data, at path: String) throws
}

public struct XattrError: Error, CustomStringConvertible, Equatable {
    public var path: String
    public var code: Int32
    public init(path: String, code: Int32) { self.path = path; self.code = code }
    public var description: String { "couldn't set an extended attribute on \(path) (errno \(code))" }
    /// The volume can't hold extended attributes at all (SMB/NAS shares, FAT,
    /// exFAT …): ENOTSUP / EOPNOTSUPP, or EPERM, which some file systems return instead.
    public var meansUnsupportedVolume: Bool { code == ENOTSUP || code == EOPNOTSUPP || code == EPERM }
}

#if os(Linux)
// Glibc's Swift module doesn't export <sys/xattr.h>; look the calls up in libc.
private typealias LGetXattr = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeMutableRawPointer?, Int) -> Int
private typealias LSetXattr = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeRawPointer?, Int, Int32) -> Int32
private let libcHandle = dlopen(nil, RTLD_NOW)
private let lgetxattrFn: LGetXattr? = dlsym(libcHandle, "lgetxattr").map { unsafeBitCast($0, to: LGetXattr.self) }
private let lsetxattrFn: LSetXattr? = dlsym(libcHandle, "lsetxattr").map { unsafeBitCast($0, to: LSetXattr.self) }
private func lgetxattr(_ p: String, _ n: String, _ b: UnsafeMutableRawPointer?, _ s: Int) -> Int {
    guard let f = lgetxattrFn else { errno = ENOTSUP; return -1 }
    return f(p, n, b, s)
}
private func lsetxattr(_ p: String, _ n: String, _ v: UnsafeRawPointer?, _ s: Int, _ fl: Int32) -> Int32 {
    guard let f = lsetxattrFn else { errno = ENOTSUP; return -1 }
    return f(p, n, v, s, fl)
}
#endif

/// The real thing: getxattr/setxattr. On Linux (tests only) attributes live in
/// the "user." namespace, so "com.apple.quarantine" is stored as "user.com.apple.quarantine".
public struct SystemExtendedAttributes: ExtendedAttributes {
    public init() {}

    static func osName(_ name: String) -> String {
        #if os(Linux)
        return "user." + name
        #else
        return name
        #endif
    }

    public func value(_ name: String, at path: String) -> Data? {
        let n = Self.osName(name)
        #if canImport(Darwin)
        let size = getxattr(path, n, nil, 0, 0, XATTR_NOFOLLOW)
        #else
        let size = lgetxattr(path, n, nil, 0)
        #endif
        guard size >= 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: max(size, 1))
        #if canImport(Darwin)
        let got = getxattr(path, n, &buf, buf.count, 0, XATTR_NOFOLLOW)
        #else
        let got = lgetxattr(path, n, &buf, buf.count)
        #endif
        guard got >= 0 else { return nil }
        return Data(buf.prefix(got))
    }

    public func set(_ name: String, _ value: Data, at path: String) throws {
        let n = Self.osName(name)
        let rc: Int32 = value.withUnsafeBytes { raw in
            #if canImport(Darwin)
            return setxattr(path, n, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
            #else
            return lsetxattr(path, n, raw.baseAddress, raw.count, 0)
            #endif
        }
        if rc != 0 { throw XattrError(path: path, code: errno) }
    }
}

/// Carries macOS quarantine (Gatekeeper's "downloaded from the internet" flag)
/// from an archive to everything extracted from it, like Archive Utility does.
public enum Quarantine {
    public static let attribute = "com.apple.quarantine"

    /// The archive's quarantine value, or nil if it isn't quarantined.
    public static func value(of archive: URL, xattrs: ExtendedAttributes) -> Data? {
        guard let v = xattrs.value(attribute, at: archive.path), !v.isEmpty else { return nil }
        return v
    }

    /// Every file, folder and symlink at or below `root`, without following symlinks.
    public static func items(under root: URL) -> [String] {
        let fm = FileManager.default
        var out: [String] = []
        func walk(_ path: String) {
            out.append(path)
            guard let a = try? fm.attributesOfItem(atPath: path), (a[.type] as? FileAttributeType) == .typeDirectory,
                  let names = try? fm.contentsOfDirectory(atPath: path) else { return }
            for n in names.sorted() { walk((path as NSString).appendingPathComponent(n)) }
        }
        walk(root.path)
        return out
    }

    static func isSymlink(_ path: String) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// Copy `value` onto every item under each root. Regular files and folders
    /// must accept it (a failure throws, so nothing unquarantined is handed out);
    /// symlinks are attempted but may refuse (Linux, some volumes) — their targets
    /// inside the tree carry the flag themselves. Returns the paths that were set.
    @discardableResult
    public static func apply(_ value: Data, to roots: [URL], xattrs: ExtendedAttributes) throws -> [String] {
        var done: [String] = []
        for root in roots {
            for path in items(under: root) {
                do {
                    try xattrs.set(attribute, value, at: path)
                    done.append(path)
                } catch {
                    if isSymlink(path) { continue }
                    throw error
                }
            }
        }
        return done
    }

    /// Propagate the archive's quarantine (if any) onto `roots`. No-op for unquarantined archives.
    @discardableResult
    public static func propagate(from archive: URL, to roots: [URL], xattrs: ExtendedAttributes) throws -> [String] {
        guard let v = value(of: archive, xattrs: xattrs) else { return [] }
        return try apply(v, to: roots, xattrs: xattrs)
    }

    /// Result of probing a folder before extracting into it.
    public enum Probe: Equatable, Sendable {
        case supported
        /// setxattr failed with ENOTSUP/EOPNOTSUPP/EPERM: the volume can't keep the tag.
        case unsupported(errno: Int32)
    }

    /// Try to tag a scratch file in `directory` (the staging folder, so it's the
    /// destination volume). Any errno other than "unsupported" is thrown (fail closed).
    public static func probe(_ value: Data, in directory: URL, xattrs: ExtendedAttributes) throws -> Probe {
        let fm = FileManager.default
        let file = directory.appendingPathComponent(".i7zip-xattr-probe-\(UUID().uuidString)")
        guard fm.createFile(atPath: file.path, contents: nil) else {
            throw XattrError(path: file.path, code: EIO)
        }
        defer { try? fm.removeItem(at: file) }
        do {
            try xattrs.set(attribute, value, at: file.path)
            return .supported
        } catch let e as XattrError where e.meansUnsupportedVolume {
            return .unsupported(errno: e.code)
        }
    }

    /// Items under `roots` (symlinks excluded) whose quarantine value isn't `value`. Used by tests.
    public static func missing(_ value: Data, under roots: [URL], xattrs: ExtendedAttributes) -> [String] {
        roots.flatMap { items(under: $0) }.filter { !isSymlink($0) && xattrs.value(attribute, at: $0) != value }
    }
}
