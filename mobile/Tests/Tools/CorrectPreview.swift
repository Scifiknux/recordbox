import Foundation
@main struct Main {
 static func main() throws {
 let a=CommandLine.arguments,source=try Data(contentsOf:URL(fileURLWithPath:a[1]))
 guard source.prefix(4)==Data("PWV4".utf8),source.count==7224 else { fatalError("Unexpected preview source") }
 var data=Data(source.prefix(24))
 for i in 0..<1200 {
 let at=24+i*6
 let bin=WaveformBin(peak:Float(source[at+3])/255,low:Float(source[at])/255,mid:Float(source[at+1])/255,high:Float(source[at+2])/255)
 data.append(ExperimentalUSBWriter.colorPreviewColumn(bin))
 }
 try data.write(to:URL(fileURLWithPath:a[2]));print("Encoded native corrected preview",data.count,"bytes")
 }
}
