import Foundation
import UniformTypeIdentifiers
import Darwin

enum FolderImport {
    struct Item: Equatable {
        let url: URL
        let playlistName: String
        var relativePath: String = ""
    }
    struct ScanResult {
        var items: [Item] = []
        var entriesSeen = 0
        var filesSeen = 0
        var foldersSeen = 0
        var skippedHidden = 0
        var skippedSymlinks = 0
        var skippedOutsideRoot = 0
        var coordinatedRootChanged = false
        var listingStrategies: Set<String> = []
        var diagnosticPaths: [String] = []
        var extensions: Set<String> = []
    }
    static func contains(_ child: URL, under root: URL, allowRoot: Bool = false) -> Bool {
        let parentParts = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let childParts = child.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        return childParts.starts(with: parentParts) && (allowRoot || childParts.count > parentParts.count)
    }
    // Files providers and sandboxed devices may not supply usable UTType metadata.
    // Recognize candidates here; AVFoundation still validates the copied audio.
    static func isAudio(pathExtension: String, reportedType: UTType?) -> Bool {
        let ext = pathExtension.lowercased()
        let known: Set<String> = ["mp3", "mp2", "wav", "wave", "aif", "aiff", "aifc", "m4a", "aac", "adts", "flac", "alac", "caf", "ogg", "oga", "opus"]
        if known.contains(ext) { return true }
        if reportedType?.conforms(to: .audio) == true { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .audio) == true
    }
    enum Failure: LocalizedError {
        case tooManyFiles
        var errorDescription: String? { "This folder contains more than 10,000 audio files. Import smaller folders separately." }
    }

    /// A stable snapshot before copying begins. Never traverse symlinks or packages.
    static func scan(_ root: URL, recursive: Bool, separatePlaylists: Bool) throws -> [Item] {
        try scanReport(root, recursive: recursive, separatePlaylists: separatePlaylists).items
    }

    struct DirectoryListing {
        let directory: URL
        let children: [URL]
        var strategy = "Foundation"
    }

    /// An independent POSIX fallback for LiveFiles/SMB listings. Propagate errno
    /// rather than representing a failed directory read as an empty folder.
    static func posixChildren(_ directory: URL) throws -> [URL] {
        guard let handle = opendir(directory.path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { closedir(handle) }
        var children = [URL]()
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(handle) else {
                let failure = errno
                if failure != 0 { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
                break
            }
            let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes in
                String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
            }
            guard let name else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            guard name != ".", name != ".." else { continue }
            children.append(directory.appendingPathComponent(name))
            guard children.count <= 20_000 else { throw Failure.tooManyFiles }
        }
        return children
    }

    static func listDirectory(_ directory: URL) throws -> DirectoryListing {
        var coordinationError: NSError?
        var result: Result<DirectoryListing, Error>?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordinationError) { coordinated in
            result = Result {
                var strategy = "Foundation URLs"
                var children = try FileManager.default.contentsOfDirectory(at: coordinated, includingPropertiesForKeys: [], options: [])
                if children.isEmpty {
                    strategy = "Foundation paths"
                    children = try FileManager.default.contentsOfDirectory(atPath: coordinated.path)
                        .map { coordinated.appendingPathComponent($0) }
                }
                if children.isEmpty {
                    strategy = "POSIX"
                    children = try posixChildren(coordinated)
                }
                return DirectoryListing(directory: coordinated, children: children, strategy: strategy)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    static func scanReport(_ root: URL, recursive: Bool, separatePlaylists: Bool,
                           readDirectory: (URL) throws -> DirectoryListing = listDirectory) throws -> ScanResult {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        var allowedRoots = [root]
        var pending: [(url: URL, components: [String])] = [(root, [])]
        var visited = Set<String>()
        var report = ScanResult()
        report.diagnosticPaths.append("Selected: " + root.absoluteString)
        while let entry = pending.popLast() {
            let directory = entry.url
            try Task.checkCancellation()
            let canonicalDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
            guard allowedRoots.contains(where: { contains(directory, under: $0, allowRoot: true) }),
                  visited.insert(canonicalDirectory.path).inserted else { continue }
            guard visited.count <= 10_000 else { throw Failure.tooManyFiles }
            let listing = try readDirectory(directory)
            report.listingStrategies.insert(listing.strategy)
            // The coordinator may vend a provider/cache URL different from
            // the selected URL. Trust only its alias for a validated directory.
            if !allowedRoots.contains(where: { contains(listing.directory, under: $0, allowRoot: true) }) {
                allowedRoots.append(listing.directory)
                report.coordinatedRootChanged = true
            }
            if report.diagnosticPaths.count < 4 { report.diagnosticPaths.append("Coordinated: " + listing.directory.absoluteString) }
            for url in listing.children {
                try Task.checkCancellation()
                report.entriesSeen += 1
                guard !url.lastPathComponent.hasPrefix(".") else { report.skippedHidden += 1; continue }
                let values = try url.resourceValues(forKeys: Set(keys))
                guard values.isSymbolicLink != true else { report.skippedSymlinks += 1; continue }
                guard allowedRoots.contains(where: { contains(url, under: $0) }) else {
                    report.skippedOutsideRoot += 1
                    if report.diagnosticPaths.count < 8 { report.diagnosticPaths.append("Rejected: " + url.absoluteString) }
                    continue
                }
                if values.isDirectory == true {
                    report.foldersSeen += 1
                    if recursive && values.isPackage != true { pending.append((url, entry.components + [url.lastPathComponent])) }
                    continue
                }
                report.filesSeen += 1
                report.extensions.insert(url.pathExtension.isEmpty ? "(no extension)" : url.pathExtension.lowercased())
                guard values.isRegularFile != false else { continue }
                var audio = isAudio(pathExtension: url.pathExtension, reportedType: nil)
                if !audio {
                    let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
                    audio = type?.conforms(to: .audio) == true
                }
                guard audio else { continue }
                report.items.append(Item(url: url, playlistName: separatePlaylists
                                  ? directory.lastPathComponent : root.lastPathComponent,
                                  relativePath: (entry.components + [url.lastPathComponent]).joined(separator: "/")))
                guard report.items.count <= 10_000 else { throw Failure.tooManyFiles }
            }
        }
        report.items.sort {
            let order = $0.url.path.localizedStandardCompare($1.url.path)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        return report
    }
}
