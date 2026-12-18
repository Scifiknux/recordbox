import Foundation

@main struct USBRootPolicyTests {
    static func main() throws {
        let url=URL(fileURLWithPath:"/Volumes/DJ TEST",isDirectory:true)
        let valid=USBDriveRoot.Facts(directory:true,symbolicLink:false,ubiquitous:false,root:true,local:true,internalDevice:false,removable:false,ejectable:true,readOnly:false,uuid:"fixture-volume",name:"DJ TEST")
        let root=try USBDriveRoot.verified(url,facts:valid)
        precondition(root.name=="DJ TEST" && root.identity.contains("fixture-volume"))
        func rejected(_ facts: USBDriveRoot.Facts) {
            do { _=try USBDriveRoot.verified(url,facts:facts);fatalError("Accepted unsafe USB selection") } catch {}
        }
        var facts=valid;facts.root=false;rejected(facts)
        facts=valid;facts.internalDevice=true;rejected(facts)
        facts=valid;facts.local=false;rejected(facts)
        facts=valid;facts.ubiquitous=true;rejected(facts)
        facts=valid;facts.ejectable=false;facts.removable=false
        precondition((try! USBDriveRoot.verified(url,facts:facts)).identity==root.identity,"External USB roots need not advertise ejectable/removable media")
        facts=valid;facts.internalDevice=nil;facts.removable=false;facts.ejectable=false;rejected(facts)
        facts=valid;facts.internalDevice=nil;facts.removable=true;facts.ejectable=false
        precondition((try! USBDriveRoot.verified(url,facts:facts)).identity==root.identity,"iOS removable USB metadata can omit internal bus information")
        facts=valid;facts.local=nil;rejected(facts)
        facts=valid;facts.uuid=nil;rejected(facts)
        facts=valid;facts.symbolicLink=true;rejected(facts)
        facts=valid;facts.readOnly=true
        precondition(tryReadOnly(url,facts))
        let temp=FileManager.default.temporaryDirectory
        do { _=try USBDriveRoot.inspect(temp);fatalError("Accepted local temporary folder") } catch {}
        if CommandLine.arguments.count>1 {
            let physical=try USBDriveRoot.inspect(URL(fileURLWithPath:CommandLine.arguments[1]))
            print("READ ONLY root inspection:",physical.name,physical.identity)
        }
        if CommandLine.arguments.count>2 {
            let captured=try JSONDecoder().decode(USBDriveRoot.Facts.self,from:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
            let iphone=try USBDriveRoot.verified(url,facts:captured)
            precondition(iphone.name=="5859028099" && iphone.identity.contains("B26CAEEC-A217-3C82-8382-C6D64B95885F"))
        }
        print("PASS: removable volume root allowed; subfolders, internal/cloud/network/unknown media, missing identity and symlinks rejected; read-only state retained")
    }
    static func tryReadOnly(_ url: URL,_ facts: USBDriveRoot.Facts) -> Bool {
        (try! USBDriveRoot.verified(url,facts:facts)).readOnly
    }
}
