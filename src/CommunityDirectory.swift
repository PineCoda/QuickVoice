import Foundation

/// Resolve each component from an open directory, including the parent of the app folder.
enum CommunityDirectory {
    static let name = "quickvoice-community"
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }
    private static let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW

    private static func child(_ name: String, in parent: Int32) throws -> Int32 {
        var fd = openat(parent, name, flags)
        if fd < 0 && errno == ENOENT {
            guard mkdirat(parent, name, 0o700) == 0 || errno == EEXIST else { throw CocoaError(.fileWriteUnknown) }
            fd = openat(parent, name, flags)
        }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o022 == 0 else {
            close(fd)
            throw CocoaError(.fileReadNoPermission)
        }
        return fd
    }

    static func openDirectory() throws -> Int32 {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = open(home.path, flags)
        guard root >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(root) }
        let config = try child(".config", in: root)
        defer { close(config) }
        return try child(name, in: config)
    }

    static func withDirectory<T>(_ body: (Int32) throws -> T) throws -> T {
        let dir = try openDirectory()
        defer { close(dir) }
        return try body(dir)
    }
}
