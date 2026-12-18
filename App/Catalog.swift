import SwiftUI
import Security

struct Release: Codable, Identifiable {
    let version: String
    let bytes: Int64
    let asset: Int
    let notes: String
    let manifest: URL?
    var id: String { version }
}

struct Listing: Codable, Identifiable {
    let id: UUID
    var title: String
    var category: String
    var about: String
    var releases: [Release]
    var current: Release? { releases.first }
}

struct CatalogError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Credentials {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.linpatcher.github",
         kSecAttrAccount as String: "catalog"]
    }
    static func read() -> String {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
    static func save(_ token: String) throws {
        if token.isEmpty {
            let result = SecItemDelete(query as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(result) else { throw CatalogError("Не удалось удалить токен.") }
            return
        }
        let attrs: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(query.merging(attrs) { $1 } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw CatalogError("Не удалось сохранить токен в Связке ключей.") }
    }
}

@MainActor final class Catalog: ObservableObject {
    @Published var apps: [Listing] = []
    @Published var writable = false
    @Published var loading = false
    @Published var notice: String?
    @Published var repository = UserDefaults.standard.string(forKey: "repository") ?? "artem-ne-arteem/LinPatcher"
    private var sha = ""
    private var busy = false
    private var generation = UUID()
    private struct Repo: Decodable { struct Rights: Decodable { let push: Bool }; let permissions: Rights? }
    private struct Blob: Decodable { let content: String; let sha: String }
    private struct RemoteID: Decodable { let id: Int }
    private struct CommitResult: Decodable { struct Content: Decodable { let sha: String }; let content: Content }
    private func request(_ path: String, _ method: String = "GET", upload: Bool = false) -> URLRequest {
        let host = upload ? "uploads.github.com" : "api.github.com"
        var req = URLRequest(url: URL(string: "https://\(host)/repos/\(repository)\(path)")!)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let token = Credentials.read()
        if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return req
    }
    private func check(_ response: URLResponse) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 409 || code == 422 { throw CatalogError("Конфликт данных. Обновите каталог и проверьте версию.") }
            throw CatalogError("GitHub вернул HTTP \(code). Проверьте репозиторий и права токена.")
        }
    }
    private func data(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.data(for: request)
        try check(response)
        return bytes
    }
    private func json(_ path: String, _ method: String, _ object: [String: Any]) throws -> URLRequest {
        var req = request(path, method)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: object)
        return req
    }
    func configure(_ repo: String, _ token: String) async throws {
        guard !busy, repo.range(of: #"^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil,
              !repo.hasSuffix("/.."), !repo.hasSuffix("/.") else { throw CatalogError("Укажите репозиторий в формате владелец/имя.") }
        try Credentials.save(token)
        repository = repo
        UserDefaults.standard.set(repo, forKey: "repository")
        apps = []; writable = false; sha = ""
        try await refresh()
    }
    func refresh() async throws {
        guard !busy else { return }
        let ticket = UUID()
        generation = ticket; loading = true
        defer { if generation == ticket { loading = false } }
        let repo = try JSONDecoder().decode(Repo.self, from: await data(request("")))
        let blob = try JSONDecoder().decode(Blob.self, from: await data(request("/contents/catalog.json")))
        guard let decoded = Data(base64Encoded: blob.content, options: .ignoreUnknownCharacters) else { throw CatalogError("Некорректный catalog.json.") }
        let entries = try JSONDecoder().decode([Listing].self, from: decoded)
        guard ticket == generation else { return }
        apps = entries; writable = repo.permissions?.push == true; sha = blob.sha
    }
    func publish(_ listing: Listing, file: URL?, version: String, notes: String, manifest: URL?) async throws {
        guard writable, !busy, !loading else { throw CatalogError("Дождитесь обновления каталога и проверьте доступ.") }
        busy = true
        defer { busy = false }
        var entry = listing
        if let file {
            guard !version.isEmpty, !entry.releases.contains(where: { $0.version == version }) else { throw CatalogError("Укажите новую версию IPA.") }
            guard file.pathExtension.lowercased() == "ipa" else { throw CatalogError("Выберите файл .ipa.") }
            let stream = try FileHandle(forReadingFrom: file)
            let header = try stream.read(upToCount: 4)
            try stream.close()
            guard header == Data([0x50,0x4b,0x03,0x04]) else { throw CatalogError("Файл не является ZIP-архивом IPA.") }
            let tag = "ipa-" + UUID().uuidString.lowercased()
            let remote = try JSONDecoder().decode(RemoteID.self, from: await data(json("/releases", "POST", ["tag_name": tag, "name": "\(entry.title) \(version)", "body": notes])))
            var up = request("/releases/\(remote.id)/assets?name=LinPatcher-\(entry.id.uuidString).ipa", "POST", upload: true)
            up.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let (body, response) = try await URLSession.shared.upload(for: up, fromFile: file)
            try check(response)
            let asset = try JSONDecoder().decode(RemoteID.self, from: body)
            let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            entry.releases.insert(Release(version: version, bytes: Int64(bytes), asset: asset.id, notes: notes, manifest: manifest), at: 0)
        }
        guard !entry.releases.isEmpty else { throw CatalogError("Добавьте IPA.") }
        var updated = apps.filter { $0.id != entry.id }
        updated.insert(entry, at: 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payload = try encoder.encode(updated).base64EncodedString()
        let result = try JSONDecoder().decode(CommitResult.self, from: await data(json("/contents/catalog.json", "PUT", ["message": "Обновление каталога: " + entry.title, "content": payload, "sha": sha])))
        sha = result.content.sha
        apps = updated
    }
    func download(_ release: Release, title: String) async throws -> URL {
        var req = request("/releases/assets/\(release.asset)")
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        let (file, response) = try await URLSession.shared.download(for: req)
        try check(response)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = title.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(50).map(String.init).joined()
        let dest = dir.appendingPathComponent((safe.isEmpty ? "Application" : safe) + ".ipa")
        try FileManager.default.moveItem(at: file, to: dest)
        return dest
    }
}
