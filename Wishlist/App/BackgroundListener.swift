import Foundation
import UIKit
import os

/// Уведомления, когда приложение свёрнуто. Push бесплатная подпись Apple не разрешает,
/// поэтому ждёт сама система: фоновая загрузка держит запрос к серверу открытым, сервер отвечает,
/// когда у партнёра есть новости, и iOS будит приложение, чтобы оно показало уведомление.
///
/// Работает, пока телефон видит сервер и приложение не смахнули из списка открытых.
@MainActor
final class BackgroundListener: NSObject {
    static let identifier = "com.wishlist.couple.listener"

    /// Забрать новое и показать уведомления.
    var onNews: () async -> Void = {}
    /// Запрос к серверу. `nil`, если ждать нечего: нет входа или пары.
    var makeRequest: () async -> URLRequest? = { nil }

    private var systemCompletion: (() -> Void)?
    private var isArming = false
    /// Сервер не умеет ждать (например, Supabase): больше не спрашиваем.
    private var isUnsupported = false
    /// Сколько раз подряд ожидание закончилось не новостями, а ошибкой.
    private var failures = 0
    private let log = Logger(subsystem: "com.wishlist.couple", category: "listener")

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.timeoutIntervalForRequest = 24 * 3600
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    /// Ставит ожидание, если его ещё нет.
    func arm() async {
        guard !isUnsupported, !isArming else { return }
        // Приложение открыли: начинаем счёт ошибок заново.
        if UIApplication.shared.applicationState == .active { failures = 0 }
        isArming = true
        defer { isArming = false }
        guard await session.allTasks.allSatisfy({ $0.state != .running }), let request = await makeRequest() else { return }
        session.downloadTask(with: request).resume()
        log.notice("Жду новостей")
    }

    func disarm() async {
        await session.allTasks.forEach { $0.cancel() }
    }

    /// Система разбудила приложение ради этой загрузки.
    func wake(completion: @escaping () -> Void) {
        systemCompletion = completion
        _ = session
    }

    private func finished(status: Int, failed: Bool, cancelled: Bool) async {
        log.notice("Ожидание закончилось: \(status)")
        if status == 404 {
            isUnsupported = true
        } else if cancelled {
            // Отменили сами: вышли из аккаунта или из пары.
        } else if failed || status != 200 {
            // Связь оборвалась (телефон уснул, пропал Wi-Fi) или устарел вход.
            // Ставим ожидание заново: система сама дождётся сети. Без этого уведомления молчали бы до открытия приложения.
            failures += 1
            if failures <= 5 {
                if status != 0 { await onNews() }
                try? await Task.sleep(for: .seconds(2))
                await arm()
            }
        } else {
            failures = 0
            await onNews()
            // Сервер успеет узнать, что новости доставлены, и не ответит на то же самое ещё раз.
            try? await Task.sleep(for: .seconds(1))
            await arm()
        }
        systemCompletion?()
        systemCompletion = nil
    }
}

extension BackgroundListener: URLSessionDownloadDelegate {
    // Сам ответ не нужен: важно только, что он пришёл.
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        let failed = error != nil
        let cancelled = (error as? URLError)?.code == .cancelled
        Task { @MainActor in await finished(status: status, failed: failed, cancelled: cancelled) }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundListener.identifier else { return completionHandler() }
        AppModel.shared.listener.wake(completion: completionHandler)
    }
}
