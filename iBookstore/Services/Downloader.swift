import Foundation

/// 有進度回報的下載器。下載完成後回傳一個暫存檔位置，呼叫端負責搬到正式位置。
final class Downloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = Downloader()

    enum DownloadError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(let code): return "伺服器回應 \(code)"
            }
        }
    }

    private struct Handler {
        let expectedSize: Int64?
        let progress: @Sendable (Double) -> Void
        let continuation: CheckedContinuation<URL, Error>
        var lastReported: Double = 0
    }

    private let lock = NSLock()
    private var handlers: [Int: Handler] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.default
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func download(from url: URL,
                  expectedSize: Int64? = nil,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: url)
            lock.withLock {
                handlers[task.taskIdentifier] = Handler(expectedSize: expectedSize,
                                                        progress: progress,
                                                        continuation: continuation)
            }
            task.resume()
        }
    }

    private func takeHandler(_ task: URLSessionTask) -> Handler? {
        lock.withLock { handlers.removeValue(forKey: task.taskIdentifier) }
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let report: (@Sendable (Double) -> Void, Double)? = lock.withLock {
            guard var handler = handlers[downloadTask.taskIdentifier] else { return nil }
            let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : (handler.expectedSize ?? 0)
            guard total > 0 else { return nil }
            let fraction = min(1, Double(totalBytesWritten) / Double(total))
            guard fraction - handler.lastReported >= 0.01 || fraction >= 1 else { return nil }
            handler.lastReported = fraction
            handlers[downloadTask.taskIdentifier] = handler
            return (handler.progress, fraction)
        }
        if let (callback, fraction) = report { callback(fraction) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let handler = takeHandler(downloadTask) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            handler.continuation.resume(throwing: DownloadError.http(http.statusCode))
            return
        }
        // location 在這個方法結束後就會被系統刪除，必須立刻搬走。
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: tmp)
            handler.continuation.resume(returning: tmp)
        } catch {
            handler.continuation.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let handler = takeHandler(task) else { return }
        handler.continuation.resume(throwing: error)
    }
}
