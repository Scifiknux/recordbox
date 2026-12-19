import Foundation

@main struct USBVerifiedContentIndexTests {
    static func main() {
        let path="Contents/song.wav",date=Date(timeIntervalSince1970:100)
        let entry=ExperimentalUSBWriter.Entry(path:path,bytes:123,sha256:String(repeating:"a",count:64))
        let receipt=ExperimentalUSBWriter.Manifest(id:"published",created:date,tracks:1,playlists:0,files:[entry])
        let baseline=USBChangeSnapshot(files:[path:.init(bytes:123,modified:date)])
        func index(_ current:USBChangeSnapshot?,_ id:String="published",_ verified:USBChangeSnapshot?=baseline)->[String:String] {
            USBVerifiedContentIndex.hashes(receipt:receipt,expectedManifestID:id,verified:verified,current:current)
        }
        precondition(index(baseline)[path]==entry.sha256)
        precondition(index(baseline,"another").isEmpty)
        precondition(index(baseline,"published",nil).isEmpty)
        precondition(index(nil).isEmpty)
        precondition(index(USBChangeSnapshot(files:[:])).isEmpty)
        var changed=baseline;changed.files[path]!.modified=date.addingTimeInterval(2)
        precondition(index(changed).isEmpty,"Metadata-changed audio must be rehashed")
        changed=baseline;changed.files[path]!.bytes=124
        precondition(index(changed).isEmpty,"Size changes must be rehashed")
        changed=baseline;changed.version=1
        precondition(index(changed).isEmpty,"Old provider path formats are not trusted")
        print("PASS: verified unchanged audio reuses hashes; changed/missing/unknown receipt and snapshot versions require reads")
    }
}
