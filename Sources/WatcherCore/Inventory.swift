import Foundation

public struct Inventory: Equatable, Sendable {
    public let host: String
    public let engine: String
    public let models: [Model]
    public struct Model: Equatable, Sendable {
        public let name: String
        public let loaded: Bool?
        public let bytes: UInt64?
    }

    public static func origin(_ text: String) -> URL? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains("\\"), !raw.contains("%"), !raw.contains("@"),
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) }),
              let parts = URLComponents(string: raw),
              ["http","https"].contains(parts.scheme?.lowercased()),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/", "/v1", "/v1/", "/v1/models", "/api/v1/models"].contains(parts.path),
              (1...65535).contains(parts.port ?? 80),
              let url = parts.url else { return nil }
        return url.baseOrigin
    }

    public static func parse(_ data: Data, origin: URL, native: Bool) -> Inventory? {
        guard data.count <= 524288,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json[native ? "models" : "data"] as? [[String: Any]] else { return nil }
        let models = rows.prefix(256).compactMap { row -> Model? in
            guard let raw = row[native ? "key" : "id"] as? String, !raw.isEmpty else { return nil }
            let last = raw.hasPrefix("/") ? (raw as NSString).lastPathComponent : raw
            let name = String(last.prefix(160)).components(separatedBy: .controlCharacters).joined()
            guard !name.isEmpty else { return nil }
            let loaded = native ? (row["loaded_instances"] as? [Any]).map { !$0.isEmpty } : nil
            return Model(name: name, loaded: loaded, bytes: native ? row["size_bytes"] as? UInt64 : nil)
        }
        guard rows.isEmpty || !models.isEmpty else { return nil }
        return Inventory(host: origin.absoluteString, engine: native ? "LM Studio" : "OpenAI compatible",
                         models: models.sorted { ($0.loaded == true ? 0 : 1, $0.name) < ($1.loaded == true ? 0 : 1, $1.name) })
    }
}

private extension URL {
    var baseOrigin: URL? {
        guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return nil }
        parts.path = ""
        return parts.url
    }
}
