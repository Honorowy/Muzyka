import Foundation

/// Pobiera jeden plik z postępem i możliwością anulowania (Task.cancel).
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var task: URLSessionDownloadTask?
    private var cont: CheckedContinuation<Void, Error>?
    private var dest: URL?
    private var onProgress: ((Double) -> Void)?
    private let lock = NSLock()
    private var finished = false
    private var failure: Error?

    func download(_ url: URL, to dest: URL, progress: @escaping (Double) -> Void) async throws {
        self.dest = dest
        self.onProgress = progress
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                self.cont = c
                let t = s.downloadTask(with: url)
                self.task = t
                t.resume()
                if Task.isCancelled { t.cancel() }
            }
        } onCancel: { [weak self] in
            self?.task?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let r = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(r.statusCode) {
            failure = URLError(.badServerResponse)
            return
        }
        do {
            guard let d = dest else { throw URLError(.cannotCreateFile) }
            try? FileManager.default.removeItem(at: d)
            try FileManager.default.moveItem(at: location, to: d)
        } catch {
            failure = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        lock.unlock()
        if let e = error ?? failure {
            cont?.resume(throwing: e)
        } else {
            cont?.resume()
        }
        cont = nil
    }
}
