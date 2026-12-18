import Foundation

@MainActor
public final class DownloadManager: NSObject, ObservableObject {
    @Published public private(set) var states: [String: DownloadState] = [:]

    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var taskToBookId: [Int: String] = [:]
    private var completionHandlers: [String: (Result<URL, Error>) -> Void] = [:]
    private lazy var downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    public let booksDirectory: URL

    public override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.booksDirectory = docs.appendingPathComponent("ShioriBooks", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
    }

    public func localURL(for item: MangaItem) -> URL? {
        if let fileName = item.localFileName {
            return booksDirectory.appendingPathComponent(fileName)
        }
        let defaultName = "\(item.id).\(item.fileExtension)"
        let candidate = booksDirectory.appendingPathComponent(defaultName)
        if FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    public func isDownloaded(_ item: MangaItem) -> Bool {
        guard let url = localURL(for: item) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    public func state(for item: MangaItem) -> DownloadState {
        if let active = states[item.id] {
            return active
        }
        return isDownloaded(item) ? .downloaded : .notDownloaded
    }

    public func startDownload(
        item: MangaItem,
        jellyfinClient: JellyfinClient,
        onComplete: @escaping (Result<URL, Error>) -> Void
    ) {
        guard let jfItemId = item.jellyfinItemId else {
            onComplete(.failure(JellyfinError.invalidURL))
            return
        }
        if activeTasks[item.id] != nil {
            return
        }
        do {
            let request = try jellyfinClient.downloadURLRequest(for: jfItemId)
            let task = downloadSession.downloadTask(with: request)
            activeTasks[item.id] = task
            taskToBookId[task.taskIdentifier] = item.id
            completionHandlers[item.id] = onComplete
            states[item.id] = .downloading(progress: 0.0)
            task.resume()
        } catch {
            states[item.id] = .failed(error.localizedDescription)
            onComplete(.failure(error))
        }
    }

    public func cancelDownload(bookId: String) {
        if let task = activeTasks.removeValue(forKey: bookId) {
            taskToBookId.removeValue(forKey: task.taskIdentifier)
            task.cancel()
        }
        completionHandlers.removeValue(forKey: bookId)
        states[bookId] = .notDownloaded
    }

    public func deleteDownloadedFile(for item: MangaItem) {
        if let url = localURL(for: item), FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
        states[item.id] = .notDownloaded
    }

    public func totalDownloadedBytes() -> Int64 {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: booksDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            return 0
        }
        return files.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }

    public var activeDownloadCount: Int {
        activeTasks.count
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let taskId = downloadTask.taskIdentifier
        let progress = totalBytesExpectedToWrite > 0
            ? min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
            : 0.0
        Task { @MainActor in
            if let bookId = self.taskToBookId[taskId] {
                self.states[bookId] = .downloading(progress: progress)
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let taskId = downloadTask.taskIdentifier
        let tempCopy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        let copyResult: Result<URL, Error>
        do {
            try FileManager.default.copyItem(at: location, to: tempCopy)
            copyResult = .success(tempCopy)
        } catch {
            copyResult = .failure(error)
        }

        Task { @MainActor in
            guard let bookId = self.taskToBookId.removeValue(forKey: taskId) else {
                try? FileManager.default.removeItem(at: tempCopy)
                return
            }
            self.activeTasks.removeValue(forKey: bookId)
            let handler = self.completionHandlers.removeValue(forKey: bookId)

            switch copyResult {
            case .success(let stagedURL):
                let dest = self.booksDirectory.appendingPathComponent("\(bookId).epub")
                do {
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.moveItem(at: stagedURL, to: dest)
                    self.states[bookId] = .downloaded
                    handler?(.success(dest))
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    self.states[bookId] = .failed(error.localizedDescription)
                    handler?(.failure(error))
                }
            case .failure(let error):
                self.states[bookId] = .failed(error.localizedDescription)
                handler?(.failure(error))
            }
        }
    }

    nonisolated public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else { return }
        let taskId = task.taskIdentifier
        Task { @MainActor in
            guard let bookId = self.taskToBookId.removeValue(forKey: taskId) else { return }
            self.activeTasks.removeValue(forKey: bookId)
            let handler = self.completionHandlers.removeValue(forKey: bookId)
            if (error as NSError).code == NSURLErrorCancelled {
                self.states[bookId] = .notDownloaded
            } else {
                self.states[bookId] = .failed(error.localizedDescription)
                handler?(.failure(error))
            }
        }
    }
}
