import Foundation

/// The livescope server's API. Answers are parsed off the main thread.
enum API {
    static let host = "https://livescope.kyleboas.com"
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 120                  // the past and the traffic around a flight can take over 30 s
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c)
    }()

    struct Bad: Error {}

    static func data(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var r = URLRequest(url: url); r.cachePolicy = .useProtocolCachePolicy
        if url.path == "/api/live" { r.timeoutInterval = 20 }    // the feed: a stuck request is given up, and asked again
        let (d, resp) = try await session.data(for: r)
        guard let h = resp as? HTTPURLResponse else { throw Bad() }
        return (d, h)
    }

    static func url(_ path: String, _ q: [(String, String)] = []) -> URL {
        var c = URLComponents(string: host + "/api/live" + (path.isEmpty ? "" : "/" + path))!
        if !q.isEmpty { c.queryItems = q.map { URLQueryItem(name: $0.0, value: $0.1) } }
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    /// A JSON answer, turned into what's wanted off the main thread.
    static func get<T>(_ url: URL, _ parse: @escaping (Any) throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) {
            let (d, _) = try await data(url)
            return try parse(JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]))
        }.value
    }
    static func get<T>(_ path: String, _ q: [(String, String)] = [], _ parse: @escaping (Any) throws -> T) async throws -> T {
        try await get(url(path, q), parse)
    }
    static func object(_ path: String, _ q: [(String, String)] = []) async throws -> Obj {
        try await get(path, q) { guard let o = $0 as? Obj else { throw Bad() }; return o }
    }

    /// A map file that comes with the app.
    static func bundled(_ name: String) -> Any? {
        guard let u = Bundle.main.url(forResource: name, withExtension: "json"), let d = try? Data(contentsOf: u) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }
}
