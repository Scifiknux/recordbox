import Foundation

@main struct CoreTests {
    static func main() throws {
        let input = """
        <?xml version="1.0" encoding="UTF-8"?>
        <DJ_PLAYLISTS Version="1.0.0">
          <COLLECTION Entries="2">
            <TRACK TrackID="12" Name="Night &amp; Day" Artist="Example" AverageBpm="126.5" Tonality="8A" TotalTime="305" Rating="204" Location="file://localhost/Music/night.mp3"/>
            <TRACK TrackID="99" Name="Afterglow" Artist="Example" AverageBpm="128" Tonality="9A" TotalTime="360" Location="file://localhost/Music/after.mp3"/>
          </COLLECTION>
          <PLAYLISTS><NODE Type="0" Name="ROOT"><NODE Type="0" Name="Gig"><NODE Type="1" Name="Opening" KeyType="0" Entries="2"><TRACK Key="99"/><TRACK Key="12"/></NODE></NODE></NODE></PLAYLISTS>
        </DJ_PLAYLISTS>
        """
        let imported = try CollectionXML.read(Data(input.utf8))
        precondition(imported.tracks.count == 2 && imported.playlists.count == 1)
        precondition(imported.tracks[0].title == "Night & Day" && imported.tracks[0].rating == 4)
        precondition(imported.tracks[0].bpm == 126.5 && imported.tracks[0].matches("night 8A"))
        precondition(imported.playlists[0].name == "Gig / Opening")
        precondition(imported.tracks(in: imported.playlists[0]).map(\.title) == ["Afterglow", "Night & Day"])

        var local = imported
        let id = local.playlists[0].id
        local.move(in: id, from: IndexSet(integer: 0), to: 2)
        precondition(local.tracks(in: local.playlists[0]).map(\.title) == ["Night & Day", "Afterglow"])
        local.add(local.tracks[0].id, to: id)
        precondition(local.playlists[0].trackIDs.count == 2)
        local.tracks[0].notes = "Mobile edit"
        local.merge(try CollectionXML.read(Data(input.utf8)))
        precondition(local.tracks.count == 2 && local.tracks[0].notes == "Mobile edit")
        precondition(local.playlists.count == 2 && local.playlists[1].name == "Gig / Opening (2)")
        precondition(local.addPlaylist("  ") == nil)
        let added = local.addPlaylist("New")!
        local.add(local.tracks[0].id, to: added)
        precondition(local.playlists.last?.trackIDs == [local.tracks[0].id])

        let (export, omitted) = CollectionXML.write(playlist: local.playlists[0], library: local)
        precondition(omitted == 0)
        let roundtrip = try CollectionXML.read(export)
        precondition(roundtrip.tracks(in: roundtrip.playlists[0]).map(\.title) == ["Night & Day", "Afterglow"])
        precondition(roundtrip.tracks[0].notes == "Mobile edit")
        let demo = Library.example
        precondition(CollectionXML.write(playlist: demo.playlists[0], library: demo).1 == 4)

        let persisted = try JSONDecoder().decode(Library.self, from: JSONEncoder().encode(local))
        precondition(persisted == local)

        do {
            _ = try CollectionXML.read(Data("<not-a-collection/>".utf8))
            fatalError("Accepted unsupported XML")
        } catch CollectionError.unsupported {}
        print("PASS: XML import/export, order, search, rating, deduplication, safe reimport, local-only export, playlist edits, JSON round trip and unsupported XML")
    }
}
