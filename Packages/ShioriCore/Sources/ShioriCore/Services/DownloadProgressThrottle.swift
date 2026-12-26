import Foundation

/// Lock-protected progress throttle shared with URLSession's delegate queue.
///
/// An update is emitted when it is the first for the task, when the download is complete (`progress >= 1`),
/// or when **both** at least 120 ms have elapsed **and** progress advanced by at least 2 % since the last emit.
final class DownloadProgressThrottle: @unchecked Sendable {
    static let minInterval: CFAbsoluteTime = 0.12
    static let minDelta: Double = 0.02

    private let lock = NSLock()
    private var lastEmit: [Int: (time: CFAbsoluteTime, progress: Double)] = [:]

    func shouldEmit(taskId: Int, progress: Double, now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let prev = lastEmit[taskId], progress < 1.0 {
            let elapsed = now - prev.time
            let delta = abs(progress - prev.progress)
            guard elapsed >= Self.minInterval && delta >= Self.minDelta else {
                return false
            }
        }
        lastEmit[taskId] = (now, progress)
        return true
    }

    func clear(taskId: Int) {
        lock.lock()
        lastEmit.removeValue(forKey: taskId)
        lock.unlock()
    }
}
