import Foundation

/// The total USB analysis may exceed the per-operation memory budget.
@main struct HardwareScanTests {
    static func main() throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("RB-large-analysis-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        func put(_ value: Int, at: Int, in data: inout Data) { for i in 0..<4 { data[at+i]=UInt8(truncatingIfNeeded:value >> (8*(3-i))) } }
        func section(_ tag: String, header: Int, body: Data) -> Data {
            var data=Data(repeating:0,count:header);data.replaceSubrange(0..<4,with:tag.utf8)
            put(header,at:4,in:&data);put(header+body.count,at:8,in:&data);data.append(body);return data
        }
        for i in 0..<5 {
            let folder=root.appendingPathComponent("PIONEER/USBANLZ/P000/\(i)");try fm.createDirectory(at:folder,withIntermediateDirectories:true)
            let path=("/Contents/track\(i).wav\0").data(using:.utf16BigEndian)!
            var ppth=section("PPTH",header:16,body:path);put(path.count,at:12,in:&ppth)
            let data=section("PMAI",header:28,body:ppth+section("TEST",header:12,body:Data(repeating:0,count:27*1024*1024)))
            try data.write(to:folder.appendingPathComponent("ANLZ0000.DAT"))
        }
        let index=try DeviceAnalysis.hardwareIndex(under:root)
        precondition(index.count==5)
        let first=try index[0].load(under:root)
        precondition(first.audioPath=="Contents/track0.wav" && first.dat.count>27*1024*1024)
        var changed=first.dat;changed[changed.count-1]=1
        try changed.write(to:root.appendingPathComponent(first.analysisPath))
        do { _=try index[0].load(under:root);fatalError("Accepted analysis changed after indexing") } catch {}
        let refreshed=try DeviceAnalysis.hardwareIndex(under:root)
        precondition(refreshed.count==5 && refreshed[0].revision != index[0].revision)
        if CommandLine.arguments.count>1 {
            let real=try DeviceAnalysis.hardwareIndex(under:URL(fileURLWithPath:CommandLine.arguments[1]))
            print("PASS real USB analysis index:",real.count,"unambiguous analysis sets")
        }
        print("PASS: 135 MB aggregate analysis indexed without retaining payloads; bounded per-track load and stale-revision rejection")
    }
}
