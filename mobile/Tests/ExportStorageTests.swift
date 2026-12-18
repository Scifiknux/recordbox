import Foundation

@main struct ExportStorageTests {
    static func main() throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-export-storage-"+UUID().uuidString)
        let parent=root.appendingPathComponent("Experimental Exports"),original=root.appendingPathComponent("Audio/original.wav")
        try fm.createDirectory(at:original.deletingLastPathComponent(),withIntermediateDirectories:true);try Data("library audio".utf8).write(to:original)
        defer { try? fm.removeItem(at:root) }
        let marker=Data("Experimental OneLibrary export building; not ready for hardware.\n".utf8)
        func attempt(_ name: String=UUID().uuidString+".stage") throws -> URL {
            let url=parent.appendingPathComponent(name)
            try fm.createDirectory(at:url.appendingPathComponent("Contents"),withIntermediateDirectories:true)
            try marker.write(to:url.appendingPathComponent("BUILDING.txt"))
            try Data(repeating:42,count:2048).write(to:url.appendingPathComponent("Contents/copy.wav"));return url
        }
        let failed=try attempt(),partial=try attempt(),kept=try attempt(),ready=try attempt(),foreign=try attempt(),unknown=try attempt("notes.stage"),linked=try attempt()
        try Data("validated manifest sentinel".utf8).write(to:ready.appendingPathComponent("Recordbox-Experimental-Export.json"))
        try Data("user notes".utf8).write(to:foreign.appendingPathComponent("notes.txt"))
        try fm.createSymbolicLink(at:linked.appendingPathComponent("Contents/link"),withDestinationURL:original)
        let keep:Set<String>=[kept.lastPathComponent]
        let candidates=try ExperimentalUSBWriter.failedExports(under:parent,keeping:keep)
        precondition(Set(candidates.map(\.id))==[failed.lastPathComponent,partial.lastPathComponent])
        precondition(candidates.allSatisfy { $0.bytes==2048+Int64(marker.count) })
        let selected:Set<String>=[failed.lastPathComponent,ready.lastPathComponent,kept.lastPathComponent,foreign.lastPathComponent,unknown.lastPathComponent,linked.lastPathComponent,"../Audio"]
        let count=try ExperimentalUSBWriter.clearFailedExports(selected,under:parent,keeping:keep)
        precondition(count==1 && !fm.fileExists(atPath:failed.path))
        for protected in [ready,kept,foreign,unknown,linked] { precondition(fm.fileExists(atPath:protected.path)) }
        // Interrupted cleanup leaves the ownership marker until all large data is removed.
        try fm.removeItem(at:partial.appendingPathComponent("Contents/copy.wav"))
        let retry=try ExperimentalUSBWriter.failedExports(under:parent,keeping:keep)
        precondition(retry.map(\.id)==[partial.lastPathComponent])
        let remaining=try ExperimentalUSBWriter.clearFailedExports([partial.lastPathComponent],under:parent,keeping:keep)
        precondition(remaining==1 && !fm.fileExists(atPath:partial.path))
        let sentinel=try Data(contentsOf:original);precondition(sentinel==Data("library audio".utf8))
        let linkedParent=root.appendingPathComponent("Linked Exports");try fm.createSymbolicLink(at:linkedParent,withDestinationURL:parent)
        do { _=try ExperimentalUSBWriter.clearFailedExports([kept.lastPathComponent],under:linkedParent);fatalError("Traversed symbolic-link storage root") } catch {}
        precondition(fm.fileExists(atPath:kept.path))
        print("PASS: failed-only storage measurement/removal; ready/active/unknown and symlink protection; selected attempts only; interruption retry; library audio untouched")
    }
}
