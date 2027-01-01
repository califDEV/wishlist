import Foundation

/// Копия данных на телефоне. Приложение открывается и работает без сети,
/// а сервер догоняет, когда связь появится.
actor LocalCache {
    enum File: String, CaseIterable, Sendable {
        case couple, wishes, events, messages, chat, outbox, sync
    }

    private let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    func read<Value: Codable & Sendable>(_ file: File, as type: Value.Type = Value.self) throws -> Value? {
        try JSONFile<Value>(url: url(file)).read()
    }

    func write<Value: Codable & Sendable>(_ value: Value, to file: File) throws {
        try JSONFile<Value>(url: url(file)).write(value)
    }

    func remove(_ files: [File]) {
        for file in files {
            try? FileManager.default.removeItem(at: url(file))
        }
    }

    private func url(_ file: File) -> URL {
        directory.appending(path: "\(file.rawValue).json")
    }
}

actor LocalImageStorage: ImageStorage {
    private let directory: URL

    init(directory: URL) {
        self.directory = directory.appending(path: "images")
    }

    func data(for id: UUID) throws -> Data {
        try Data(contentsOf: url(for: id))
    }

    func save(_ data: Data, id: UUID) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: id), options: .atomic)
    }

    func delete(id: UUID) throws {
        let url = url(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func url(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).jpg")
    }
}

/// Картинки: сначала с телефона, а если там нет — с сервера, с сохранением на телефон.
actor CachedImageStorage: ImageStorage {
    typealias Download = @Sendable (UUID) async throws -> Data

    private let local: LocalImageStorage
    private var download: Download?

    init(local: LocalImageStorage) {
        self.local = local
    }

    func setDownload(_ download: Download?) {
        self.download = download
    }

    func data(for id: UUID) async throws -> Data {
        if let data = try? await local.data(for: id) { return data }
        guard let download else { throw CocoaError(.fileNoSuchFile) }
        let data = try await download(id)
        try? await local.save(data, id: id)
        return data
    }

    /// Только то, что уже лежит на телефоне.
    func local(_ id: UUID) async throws -> Data {
        try await local.data(for: id)
    }

    func save(_ data: Data, id: UUID) async throws {
        try await local.save(data, id: id)
    }

    func delete(id: UUID) async throws {
        try await local.delete(id: id)
    }

    func deleteAll() async {
        await local.deleteAll()
    }
}
