// Linear: show the issues assigned to you, next to the to-dos.
// Uses a personal API key (Linear → Settings → Security & access → Personal API keys), kept in the
// login keychain and sent only to api.linear.app. Read-only: shuin never changes anything in Linear.
import Foundation
import Security

struct LinearIssue: Equatable, Identifiable {
    let identifier: String
    let title: String
    let url: String
    let stateName: String
    let stateType: String
    let priority: Int
    let dueDate: String?

    var id: String { identifier }

    /// "started" sorts before "unstarted"; then by priority (1 urgent … 4 low, 0 none last).
    static func ordered(_ a: LinearIssue, _ b: LinearIssue) -> Bool {
        let rank = { (s: String) in s == "started" ? 0 : 1 }
        if rank(a.stateType) != rank(b.stateType) { return rank(a.stateType) < rank(b.stateType) }
        let p = { (n: Int) in n == 0 ? 5 : n }
        if p(a.priority) != p(b.priority) { return p(a.priority) < p(b.priority) }
        return a.identifier < b.identifier
    }
}

enum LinearError: Error, Equatable {
    case noKey, badKey, network(String), response(String)

    var message: String {
        switch self {
        case .noKey: return tr("Add a Linear API key from the ⚙ menu.", "⚙ のメニューから Linear の API キーを入れてください。")
        case .badKey: return tr("Linear did not accept the API key.", "Linear が API キーを受け付けませんでした。")
        case .network(let m): return tr("Could not reach Linear: ", "Linear につながりません: ") + m
        case .response(let m): return tr("Unexpected answer from Linear: ", "Linear から思わぬ答え: ") + m
        }
    }
}

enum Linear {
    static let endpoint = URL(string: "https://api.linear.app/graphql")!
    static let keychainService = "com.github.hina-kura49.shuin.linear"
    /// Where the key was kept when the app was called TodoBar; read once and moved over.
    static let oldKeychainService = "com.github.hina-kura49.todobar.linear"
    static let activeCycleOnlyKey = "linearActiveCycleOnly"

    /// The GraphQL query: open issues assigned to me (not done, not canceled, not in triage or backlog).
    static func query(activeCycleOnly: Bool) -> String {
        let cycle = activeCycleOnly ? ", cycle: { isActive: { eq: true } }" : ""
        return """
        query { viewer { assignedIssues(first: 50, filter: { state: { type: { in: ["unstarted", "started"] } }\(cycle) }) {
          nodes { identifier title url priority dueDate state { name type } } } } }
        """
    }

    static func parse(_ data: Data) -> Result<[LinearIssue], LinearError> {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(.response("not JSON"))
        }
        if let errors = obj["errors"] as? [[String: Any]], !errors.isEmpty {
            let msg = errors.compactMap { $0["message"] as? String }.joined(separator: "; ")
            let auth = errors.contains {
                (($0["extensions"] as? [String: Any])?["code"] as? String) == "AUTHENTICATION_ERROR"
            }
            return .failure(auth ? .badKey : .response(msg))
        }
        guard let nodes = (((obj["data"] as? [String: Any])?["viewer"] as? [String: Any])?["assignedIssues"]
            as? [String: Any])?["nodes"] as? [[String: Any]]
        else { return .failure(.response("no issues in the answer")) }
        let issues = nodes.compactMap { n -> LinearIssue? in
            guard let ident = n["identifier"] as? String, let title = n["title"] as? String,
                  let url = n["url"] as? String, let state = n["state"] as? [String: Any]
            else { return nil }
            return LinearIssue(identifier: ident, title: title, url: url,
                               stateName: state["name"] as? String ?? "", stateType: state["type"] as? String ?? "",
                               priority: n["priority"] as? Int ?? 0, dueDate: n["dueDate"] as? String)
        }
        return .success(issues.sorted(by: LinearIssue.ordered))
    }

    static func fetch(key: String, activeCycleOnly: Bool, done: @escaping (Result<[LinearIssue], LinearError>) -> Void) {
        var req = URLRequest(url: endpoint, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query(activeCycleOnly: activeCycleOnly)])
        URLSession.shared.dataTask(with: req) { data, resp, err in
            if let err { return done(.failure(.network(err.localizedDescription))) }
            if (resp as? HTTPURLResponse)?.statusCode == 401 { return done(.failure(.badKey)) }
            guard let data else { return done(.failure(.network("no data"))) }
            done(parse(data))
        }.resume()
    }

    // MARK: keychain

    static func loadKey() -> String? {
        if let k = read(keychainService) { return k }
        // a key saved by TodoBar: move it to Shuin's name
        guard let old = read(oldKeychainService) else { return nil }
        if saveKey(old) {
            SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: oldKeychainService] as CFDictionary)
        }
        return old
    }

    private static func read(_ service: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func saveKey(_ key: String?) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService]
        SecItemDelete(base as CFDictionary)
        guard let key, !key.isEmpty else { return true }
        var add = base
        add[kSecAttrAccount as String] = "personal-api-key"
        add[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
