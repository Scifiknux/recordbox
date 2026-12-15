import Foundation

@main struct PairingTests {
    static func main() throws {
        let token = String(repeating: "X", count: 43)
        let pin = String(repeating: "a", count: 64)
        func code(_ url: String, _ secret: String = token, _ fingerprint: String = pin) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["url": url, "token": secret, "fingerprint": fingerprint])
            return "RB1." + data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let valid = try DesktopPairing.parse(code("https://192.168.1.5:8743"))
        precondition(valid.url.host == "192.168.1.5" && valid.fingerprint == pin)
        _ = try DesktopPairing.parse(code("https://my-mac.local:8743"))
        for rejected in [
            "http://192.168.1.5:8743", "https://203.0.113.1:8743",
            "https://192.168.1.5:8743/path", "https://192.168.1.5:8743/?token=bad",
            "https://user@192.168.1.5:8743", "https://192.168.1.5:8743/#bad"
        ] {
            do {
                _ = try DesktopPairing.parse(code(rejected))
                fatalError("Accepted invalid URL")
            } catch SyncError.invalidPairing {}
        }
        do { _ = try DesktopPairing.parse(code("https://192.168.1.5:8743", "short")); fatalError("Accepted short token") }
        catch SyncError.invalidPairing {}
        do { _ = try DesktopPairing.parse(code("https://192.168.1.5:8743", token, "bad")); fatalError("Accepted invalid pin") }
        catch SyncError.invalidPairing {}
        print("PASS: HTTPS/private host pairing validation, credentials and fingerprint validation")
    }
}
