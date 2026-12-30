import Foundation

/// Pobiera jeden plik z postępem i możliwością anulowania (Task.cancel).
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var cont: CheckedContinuation<Void, Error>?
    private var dest: URL?
    private var onProgress: ((Double) -> Void)?
    private var finished = false
    private var failure: Error?

    func download(_ url: URL, to dest: URL, progress: @escaping (Double) -> Void) async throws {
        lock.lock()
        self.dest = dest
        self.onProgress = progress
        self.finished = false
        self.failure = nil
        lock.unlock()

        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let downloadTask = session.downloadTask(with: url)
                lock.lock()
                cont = continuation
                task = downloadTask
                let cancelled = Task.isCancelled
                lock.unlock()
                if cancelled { downloadTask.cancel() }
                downloadTask.resume()
            }
        } onCancel: {
            self.lock.lock()
            let downloadTask = self.task
            self.lock.unlock()
            downloadTask?.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        lock.lock()
        let callback = onProgress
        lock.unlock()
        callback?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let response = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(response.statusCode) {
            lock.lock()
            failure = URLError(.badServerResponse)
            lock.unlock()
            return
        }

        lock.lock()
        let destination = dest
        lock.unlock()

        do {
            guard let destination else { throw URLError(.cannotCreateFile) }
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            lock.lock()
            failure = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let continuation = cont
        cont = nil
        let resultError = error ?? failure
        self.task = nil
        lock.unlock()

        if let resultError {
            continuation?.resume(throwing: resultError)
        } else {
            continuation?.resume()
        }
    }
}
