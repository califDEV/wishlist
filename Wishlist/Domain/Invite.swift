import Foundation

/// Код приглашения в пару.
struct Invite: Decodable, Equatable, Sendable {
    let code: String
    let expiresAt: Date

    /// «ABCD-EFGH»: так код легче продиктовать.
    var formatted: String {
        code.count == 8 ? "\(code.prefix(4))-\(code.suffix(4))" : code
    }
}

/// К кому ведёт код. Показывается перед подтверждением, чтобы не подключиться к посторонним.
struct InvitePreview: Equatable, Sendable {
    let inviterName: String
    let yourName: String
    let role: Role
}

enum PairingError: LocalizedError {
    case serverOff
    case invalidCode
    case rateLimited
    case alreadyInCouple

    var errorDescription: String? {
        switch self {
        case .serverOff: "Сервер не настроен"
        case .invalidCode: "Код не подошёл. Он действует сутки и только один раз: попросите новый"
        case .rateLimited: "Слишком много попыток. Попробуйте через час"
        case .alreadyInCouple: "Этот аккаунт уже состоит в паре"
        }
    }
}
