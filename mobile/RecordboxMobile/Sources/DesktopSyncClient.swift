import Foundation
import CryptoKit
import Security

/// The pairing code bundles a server address, temporary server-session credential,
/// and an exact certificate fingerprint. Keep it in memory, never in library.json.
struct DesktopPairing: Decodable {
    let url: URL
    let token: String
    let fingerprint: String

    static func parse(_ input: String) throws -> Self {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.hasPrefix("RB1."), code.count <= 4096 else { throw SyncError.invalidPairing }
        var encoded = String(code.dropFirst(4)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded) else { throw SyncError.invalidPairing }
        let pairing = try JSONDecoder().decode(Self.self, from: data)
        guard pairing.url.scheme?.lowercased() == "https",
              let host = pairing.url.host, Self.isLocalHost(host),
              pairing.url.port.map({ (1...65535).contains($0) }) == true,
              pairing.url.user == nil, pairing.url.password == nil, pairing.url.query == nil, pairing.url.fragment == nil,
              pairing.url.path.isEmpty || pairing.url.path == "/",
              pairing.token.count >= 40 && pairing.token.count <= 128,
              pairing.token.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }),
              pairing.fingerprint.count == 64,
              pairing.fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw SyncError.invalidPairing
        }
        return pairing
    }

    private static func isLocalHost(_ raw: String) -> Bool {
        let host = raw.lowercased()
        if host == "localhost" || host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".")
        let octets = parts.compactMap { UInt8($0) }
        guard parts.count == 4, octets.count == 4 else { return false }
        return octets[0] == 10 || octets[0] == 127 ||
            (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 172 && (16...31).contains(octets[1]))
    }
}

private final class PinnedSyncDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let pairing: DesktopPairing
    init(pairing: DesktopPairing) { self.pairing = pairing }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host.lowercased() == pairing.url.host?.lowercased(),
              challenge.protectionSpace.port == pairing.url.port,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        guard hash == pairing.fingerprint else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        // The exact certificate pin is the pairing trust anchor; TLS also
        // proves possession of its private key. This is deliberately not a
        // public-CA trust check for the companion's self-signed certificate.
        // The challenge's host and port must match the out-of-band code.
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward authorization to a different endpoint.
    }
}

enum DesktopSyncClient {
    static func fetch(_ pairing: DesktopPairing) async throws -> SyncManifest {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: PinnedSyncDelegate(pairing: pairing), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: pairing.url.appendingPathComponent("v1").appendingPathComponent("manifest"))
        request.setValue("Bearer " + pairing.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Stream and cap the response, not just an untrusted Content-Length.
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw SyncError.invalidManifest }
        guard http.statusCode == 200 else { throw SyncError.serverRejected(http.statusCode) }
        guard http.expectedContentLength <= Int64(SyncManifest.maxBytes) else { throw SyncError.tooLarge }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        for try await byte in bytes {
            if data.count >= SyncManifest.maxBytes { throw SyncError.tooLarge }
            data.append(byte)
        }
        return try SyncManifest.decode(data)
    }
}
