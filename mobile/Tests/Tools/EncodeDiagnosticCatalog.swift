import Foundation
@main struct Main {
 static func main() throws {
 let a=CommandLine.arguments
 let input=try Data(contentsOf:URL(fileURLWithPath:a[1]))
 let output=try OneLibrary.encode(input)
 try output.write(to:URL(fileURLWithPath:a[2]))
 let lib=try OneLibrary.read(output)
 print("Native readback:",lib.tracks.count,"tracks",lib.playlists.count,"playlists")
 }
}
