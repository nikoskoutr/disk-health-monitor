// ============================================================================
// File: PathSafety.swift
// Module: Layer 2 (Infrastructure & Security)
// Purpose: Canonical path & symlink resolution (POSIX realpath + statfs) to
//          prevent boot-volume symlink bypasses (e.g. /Volumes/Macintosh HD -> /)
//          and trailing-slash key mismatches across probers and safety guards.
// Concurrency: Pure stateless Sendable helpers.
// ============================================================================

import Foundation
import Darwin

enum PathSafety {
    /// Resolves symlinks and relative components via POSIX `realpath(3)`.
    /// Returns `nil` if the path does not currently exist or cannot be resolved.
    static func resolveRealPath(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let res = trimmed.withCString { cPath -> UnsafeMutablePointer<CChar>? in
            realpath(cPath, &buf)
        }
        guard res != nil else { return nil }
        return String(cString: buf)
    }

    /// Normalizes a mount key for maps/sets: resolves symlinks if the path exists,
    /// standardizes path components, and strips trailing slashes (preserving "/").
    static func canonicalMountKey(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let base = resolveRealPath(trimmed) ?? (trimmed as NSString).standardizingPath
        if base == "/" { return "/" }
        var normalized = base
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Queries Darwin `statfs(2)` for the canonical mount point (`f_mntonname`) owning `path`.
    static func canonicalMountPoint(for path: String) -> String? {
        guard let resolved = resolveRealPath(path) else { return nil }
        var st = statfs()
        let rc = resolved.withCString { statfs($0, &st) }
        guard rc == 0 else { return nil }
        let mnt = withUnsafeBytes(of: &st.f_mntonname) { raw -> String in
            let bytes = raw.bindMemory(to: UInt8.self)
            let len = bytes.firstIndex(of: 0) ?? bytes.count
            return String(decoding: bytes.prefix(len), as: UTF8.self)
        }
        return canonicalMountKey(mnt)
    }

    /// Returns true if `path` (after symlink and `statfs` mount resolution) refers to the
    /// macOS boot volume or any protected system volume.
    static func isBootOrSystemVolumePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let checkProtected: (String) -> Bool = { p in
            p == "/" ||
            p == "/System" ||
            p.hasPrefix("/System/") ||
            p == "/private" ||
            p.hasPrefix("/private/") ||
            p == "/dev" ||
            p.hasPrefix("/dev/") ||
            p == "/usr" ||
            p.hasPrefix("/usr/")
        }

        let std = (trimmed as NSString).standardizingPath
        if checkProtected(std) { return true }

        if let resolved = resolveRealPath(trimmed) {
            if checkProtected(resolved) { return true }
            if let mnt = canonicalMountPoint(for: resolved), checkProtected(mnt) {
                return true
            }
        }
        return false
    }

    /// Strict allow-list for destructive external volume actions (unmount, force-unmount,
    /// external blocker termination, external I/O throttling).
    /// Rejects `/Volumes/Macintosh HD -> /` and any symlink resolving outside `/Volumes/<name>`.
    static func isExternalSafeVolumePath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("-"),
              !trimmed.contains("\0") else {
            return false
        }

        if isBootOrSystemVolumePath(trimmed) {
            return false
        }

        let candidate: String
        if let resolved = resolveRealPath(trimmed) {
            candidate = resolved
            if let mnt = canonicalMountPoint(for: resolved) {
                guard mnt.hasPrefix("/Volumes/"), mnt.count > "/Volumes/".count else {
                    return false
                }
            }
        } else {
            // Path may already be unmounted; fall back to lexical check only if no parent symlink escapes /Volumes/
            candidate = canonicalMountKey(trimmed)
        }

        guard candidate.hasPrefix("/Volumes/"), candidate.count > "/Volumes/".count else {
            return false
        }
        let remainder = candidate.dropFirst("/Volumes/".count)
        guard !remainder.isEmpty, !remainder.contains("..") else { return false }
        return true
    }
}
