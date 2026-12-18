import Foundation

@main struct PlaylistRepairTests {
    @MainActor static func main() throws {
        let fm=FileManager.default,root=fm.temporaryDirectory.appendingPathComponent("playlist-repair-"+UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let a=Track(title:"A"),b=Track(title:"B"),c=Track(title:"C")
        let original=Playlist(name:"Funk",trackIDs:[a.id,b.id,b.id])
        var imported=Playlist(name:"Funk",trackIDs:[b.id,c.id,b.id,b.id]);imported.transferIdentity="usb:1"
        let other=Playlist(name:"Different",trackIDs:[c.id])
        let store=LibraryStore(root:root);store.change { $0.tracks=[a,b,c];$0.playlists=[original,imported,other] }
        var profile=USBSyncProfile();profile.playlistIDs=[imported.id]
        store.saveSyncProfile(profile)
        precondition(store.repairPlaylists([[original.id,imported.id]]))
        precondition(store.library.playlists.count==2 && store.library.tracks==[a,b,c])
        let combined=store.library.playlists[0]
        precondition(combined.id==original.id && combined.trackIDs==[a.id,b.id,b.id,c.id,b.id] && combined.transferIdentity=="usb:1")
        precondition(store.syncProfile().playlistIDs==[original.id])
        let backups=try fm.contentsOfDirectory(at:root.appendingPathComponent("Transfer Backups"),includingPropertiesForKeys:nil)
        let old=try JSONDecoder().decode(Library.self,from:Data(contentsOf:backups.first!))
        precondition(old.playlists==[original,imported,other])
        precondition(store.repairPlaylists([[original.id,imported.id]]),"Repair marker retry must be idempotent")
        precondition(!store.repairPlaylists([[original.id,other.id]]),"Different names must not merge")
        let source=Playlist(name:"Funk",trackIDs:[a.id,c.id])
        precondition(USBInboundComparison.playlistIndex(source,mapped:[a.id,c.id],in:store.library,origin:nil,ownExport:false)==0,"Membership changes must update uniquely named matching playlist")
        var ambiguous=store.library;ambiguous.playlists.append(Playlist(name:"Funk",trackIDs:[a.id]))
        precondition(USBInboundComparison.playlistIndex(source,mapped:[a.id,c.id],in:ambiguous,origin:nil,ownExport:false)==nil)
        precondition(USBInboundComparison.playlistIndex(source,mapped:[UUID()],in:store.library,origin:nil,ownExport:false)==nil,"Disjoint same-name lists must not silently merge")
        print("PASS: backed-up lossless playlist combination, repeated entries/order retained, sync selection remapped, idempotent retry, membership-update identity and ambiguous/disjoint protection")
    }
}
