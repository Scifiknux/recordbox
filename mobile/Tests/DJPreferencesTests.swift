import Foundation

@main struct DJPreferencesTests {
    static func main() throws {
        precondition(DJPreferences.crc(Data("123456789".utf8))==0x31c3)
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("dj-preferences-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        try fm.createDirectory(at:root.appendingPathComponent("PIONEER"),withIntermediateDirectories:true)
        let url=root.appendingPathComponent("PIONEER/DEVSETTING.DAT")
        var original=try DJPreferences.defaultFile("DEVSETTING.DAT")
        original[104+20]=0x42
        original.replaceSubrange((original.count-4)..<original.count,with:DJPreferences.word(Int(DJPreferences.crc(original.subdata(in:104..<(original.count-4))))))
        try original.write(to:url)
        var choices=DJPreferences();choices.values=["key":2,"wave":3,"brightness":133,"jogBrightness":130]
        let paths=try choices.apply(under:root)
        precondition(paths.count==3)
        let dev=try Data(contentsOf:url)
        precondition(dev[116]==2 && dev[114]==3 && dev[124]==0x42)
        precondition(dev.prefix(104)==original.prefix(104),"Preserve header/vendor/version and unselected fields")
        let second=try choices.apply(under:root);precondition(second.isEmpty,"Unchanged preferences must not rewrite files")
        for name in DJPreferences.defaults.keys {
            let data=try Data(contentsOf:root.appendingPathComponent("PIONEER/"+name))
            _=try DJPreferences.validated(data,file:name)
        }
        let my=root.appendingPathComponent("PIONEER/MYSETTING.DAT"),saved=try Data(contentsOf:my)
        var damaged=dev;damaged[110] ^= 1;try damaged.write(to:url)
        choices.values["brightness"]=129
        do { _=try choices.apply(under:root);fatalError("Corrupt settings must stop before any writes") } catch is DJPreferences.Failure {}
        let after=try Data(contentsOf:my);precondition(after==saved)
        // Standalone output for an independent struct/CRC reader on the host.
        let fixture=URL(fileURLWithPath:"/tmp/rb-dj-preference-fixture")
        try fm.createDirectory(at:fixture,withIntermediateDirectories:true)
        for name in DJPreferences.defaults.keys { try choices.merging(nil,file:name).write(to:fixture.appendingPathComponent(name)) }
        print("PASS: My Settings CRC, key/waveform/brightness encoding, unknown/header preservation, no-op and damaged-file protection")
    }
}
