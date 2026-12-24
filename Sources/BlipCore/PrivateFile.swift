// Writes files that can hold secrets, prompts or replies. Some live in
// /tmp under fixed names, where any local account can put a link or a
// file of its own first.
import Foundation

public enum PrivateFile {
    /// Replaces the file, readable by its owner only. Never follows a
    /// link in its place. Throws if another account owns what is there:
    /// in /tmp only the owner can replace a file.
    public static func replace(_ url: URL, with data: Data) throws {
        try swap(url.path, with: data, mode: 0o600)
    }

    /// Changes a file that belongs to the user: it keeps its permissions,
    /// and a link to it stays a link. A new file is private.
    public static func update(_ url: URL, with data: Data) throws {
        var target = url.resolvingSymlinksInPath().path
        var info = stat()
        if stat(target, &info) != 0 {
            guard lstat(url.path, &info) != 0 else {
                throw PrivateFileError.brokenLink(url.path)
            }
            return try swap(target, with: data, mode: 0o600)
        }
        var mode = info.st_mode & 0o777
        // Linked into a read-only place (a Nix store): only the link
        // itself can be replaced.
        if target != url.path, access((target as NSString).deletingLastPathComponent, W_OK) != 0 {
            target = url.path
            mode = 0o600
        }
        try swap(target, with: data, mode: mode)
    }

    /// Adds to a log, readable by its owner only. Refuses a file someone
    /// else put there.
    public static func append(_ data: Data, to url: URL) throws {
        // O_NONBLOCK: a pipe in its place must not hang the hook.
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw failure() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        // More than one name: a hard link to some other file of the user.
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else {
            throw PrivateFileError.notOurs(url.path)
        }
        guard fchmod(fd, 0o600) == 0 else { throw failure() }
        try file.write(contentsOf: data)
    }

    /// In one step, so nobody ever reads half a file or finds it missing,
    /// not even after a power loss.
    private static func swap(_ path: String, with data: Data, mode: mode_t) throws {
        let temporary = path + ".\(UUID().uuidString).tmp"
        let fd = open(temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw failure() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            guard fchmod(fd, mode) == 0, fsync(fd) == 0, rename(temporary, path) == 0 else { throw failure() }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    private static func failure() -> Error { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

public enum PrivateFileError: Error, LocalizedError {
    case brokenLink(String)
    case notOurs(String)

    public var errorDescription: String? {
        switch self {
        case .brokenLink(let path): return "\(path) links to a file that doesn't exist; restore it or remove the link"
        case .notOurs(let path):    return "\(path) isn't a file blip made"
        }
    }
}
