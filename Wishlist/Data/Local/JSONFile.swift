import Foundation

/// Одно значение в одном JSON-файле. Запись атомарная: либо целиком, либо никак.
struct JSONFile<Value: Codable & Sendable>: Sendable {
    let url: URL

    /// `nil`, если файла ещё нет. Повреждённый файл даёт ошибку и не затирается.
    func read() throws -> Value? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(Value.self, from: Data(contentsOf: url))
    }

    func write(_ value: Value) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
