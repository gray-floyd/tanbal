import SwiftUI

@main
struct TanbalApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

enum Config {
    // The Pi's C++ WebRTC server: direct on the LAN, via the authenticated
    // ngrok tunnel from anywhere else. resolve() picks at launch.
    static let localURL = URL(string: "http://10.0.0.227:8081")!
    static let remoteURL = URL(string: "https://testamentary-unsavorily-thurman.ngrok-free.dev")!
    private static let remoteAuth =
        "Basic " + Data("tanbal:64b0c26ef0ec6995".utf8).base64EncodedString()

    private(set) static var piURL = localURL
    private(set) static var authHeader: String?
    private(set) static var resolved = false

    /// Await until resolve() has picked local vs remote (views poll early).
    static func waitResolved() async {
        while !resolved {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    static func resolve() async {
        var req = URLRequest(url: localURL.appendingPathComponent("health"))
        req.timeoutInterval = 2
        if let (_, resp) = try? await URLSession.shared.data(for: req),
           (resp as? HTTPURLResponse)?.statusCode == 200 {
            piURL = localURL
            authHeader = nil
        } else {
            piURL = remoteURL
            authHeader = remoteAuth
        }
        resolved = true
        print("[config] using \(piURL)")
    }

    /// Request with auth attached when talking through the tunnel.
    static func request(_ path: String) -> URLRequest {
        var req = URLRequest(url: piURL.appendingPathComponent(path))
        if let authHeader { req.setValue(authHeader, forHTTPHeaderField: "Authorization") }
        return req
    }
}
