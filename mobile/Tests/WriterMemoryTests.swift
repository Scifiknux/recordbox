import Foundation
import Darwin

@main struct WriterMemoryTests {
    static func peakBytes()->Int64 {
        var usage=rusage();precondition(getrusage(RUSAGE_SELF,&usage)==0)
        return Int64(usage.ru_maxrss)
    }
    static func main() throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("writer-memory-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let source=root.appendingPathComponent("source.bin"),destination=root.appendingPathComponent("copy.bin")
        try Data().write(to:source)
        let output=try FileHandle(forWritingTo:source),chunk=Data(repeating:0x5a,count:524288)
        for _ in 0..<512 { try autoreleasepool { try output.write(contentsOf:chunk) } }
        try output.close()
        let hash=try LibraryTransfer.hash(source),before=peakBytes()
        try autoreleasepool { try ExperimentalUSBWriter.copyFile(source,to:destination,expected:hash) }
        let increase=peakBytes()-before
        print("256 MiB streamed copy peak RSS increase: \(increase) bytes")
        precondition(increase<64*1024*1024,"USB writer temporary memory must not scale with copied audio size")
        let copiedHash=try LibraryTransfer.hash(destination);precondition(copiedHash==hash)
        precondition(!fm.fileExists(atPath:destination.path+".partial"))
        print("PASS: bounded-memory USB copying and independent checksum")
    }
}
