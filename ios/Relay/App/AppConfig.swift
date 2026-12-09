import Foundation

/// One computer running the relay server.
struct Host: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
    var baseURL: URL
    var token: String

    init(id: UUID = UUID(), name: String, baseURL: URL, token: String) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.token = token
    }

    /// Parses a user- or link-supplied base URL; only http(s) URLs with a host qualify.
    static func baseURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    /// The name a host gets when none is given, e.g. from a bare URL.
    static func defaultName(for url: URL) -> String {
        url.host ?? "Mac"
    }

    /// Short address for display in the host switcher (e.g. "work-mac.ts.net" or "100.82.14.9").
    var displayAddress: String {
        if let port = baseURL.port, port != 7878, port != 80, port != 443 {
            return "\(baseURL.host ?? baseURL.absoluteString):\(port)"
        }
        return baseURL.host ?? baseURL.absoluteString
    }

    /// Up to 2 uppercase initials for the Twitter-style host avatar badge.
    var initials: String {
        let words = name
            .split { !$0.isLetter && !$0.isNumber }
            .filter { !$0.isEmpty }
        if words.count >= 2 {
            return String(words[0].prefix(1) + words[1].prefix(1)).uppercased()
        }
        if let first = words.first {
            return String(first.prefix(2)).uppercased()
        }
        return "R"
    }

    /// Stable hue index (0...7) derived from the host's UUID so each host keeps a consistent badge color.
    var hueIndex: Int {
        let bytes = id.uuid
        let sum = Int(bytes.0) + Int(bytes.1) + Int(bytes.14) + Int(bytes.15)
        return sum % 8
    }

    /// Whether two base URLs point at the same server, ignoring a trailing slash.
    func hasSameBaseURL(as url: URL) -> Bool {
        Self.normalized(baseURL) == Self.normalized(url)
    }

    private static func normalized(_ url: URL) -> String {
        var string = url.absoluteString
        while string.hasSuffix("/") {
            string.removeLast()
        }
        return string.lowercased()
    }
}

/// Values persisted in UserDefaults.
enum AppConfig {
    private enum Keys {
        static let hosts = "omp.hosts"
        static let activeHostID = "relay.activeHostID"
        static let voiceModelUnlocked = "omp.voiceModelUnlocked"
        static let lastTaskModel = "relay.lastTaskModel"
        static let lastTaskThinking = "relay.lastTaskThinking"
        static let approvePlanDefault = "relay.approvePlanDefault"
        // Pre-multi-host keys, migrated on first read.
        static let legacyServerURL = "omp.serverURL"
        static let legacyToken = "omp.token"
    }

    static var hosts: [Host] {
        get {
            if let data = UserDefaults.standard.data(forKey: Keys.hosts),
               let decoded = try? JSONDecoder().decode([Host].self, from: data) {
                return decoded
            }
            return migrateLegacyServer()
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: Keys.hosts)
        }
    }

    static var activeHostID: UUID? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Keys.activeHostID) else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            UserDefaults.standard.set(newValue?.uuidString, forKey: Keys.activeHostID)
        }
    }

    /// Set after the first successful dictation so the model can be warmed at launch.
    static var voiceModelUnlocked: Bool {
        get { UserDefaults.standard.bool(forKey: Keys.voiceModelUnlocked) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.voiceModelUnlocked) }
    }

    static var lastTaskModel: String? {
        get { UserDefaults.standard.string(forKey: Keys.lastTaskModel) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.lastTaskModel) }
    }

    static var lastTaskThinking: String? {
        get { UserDefaults.standard.string(forKey: Keys.lastTaskThinking) }
        set { UserDefaults.standard.set(newValue, forKey: Keys.lastTaskThinking) }
    }

    static var approvePlanDefault: Bool {
        get {
            if UserDefaults.standard.object(forKey: Keys.approvePlanDefault) == nil { return true }
            return UserDefaults.standard.bool(forKey: Keys.approvePlanDefault)
        }
        set { UserDefaults.standard.set(newValue, forKey: Keys.approvePlanDefault) }
    }

    private static func migrateLegacyServer() -> [Host] {
        let defaults = UserDefaults.standard
        guard let rawURL = defaults.string(forKey: Keys.legacyServerURL),
              let url = Host.baseURL(from: rawURL),
              let token = defaults.string(forKey: Keys.legacyToken)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return []
        }

        let host = Host(name: Host.defaultName(for: url), baseURL: url, token: token)
        hosts = [host]
        activeHostID = host.id
        defaults.removeObject(forKey: Keys.legacyServerURL)
        defaults.removeObject(forKey: Keys.legacyToken)
        return [host]
    }
}
