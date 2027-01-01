import Foundation

// Граница между приложением и хранилищем картинок. Экраны знают только этот протокол:
// картинка может лежать на телефоне или приехать с сервера.

protocol ImageStorage: Sendable {
    func data(for id: UUID) async throws -> Data
    func save(_ data: Data, id: UUID) async throws
    func delete(id: UUID) async throws
}
