import Foundation

/// Live download progress snapshot reported by `NetworkDownloader`.
public struct DownloadProgress: Equatable, Sendable {
    public let bytesReceived: Int64
    public let expectedBytes: Int64?

    public init(bytesReceived: Int64, expectedBytes: Int64?) {
        self.bytesReceived = max(0, bytesReceived)
        if let expectedBytes, expectedBytes > 0 {
            self.expectedBytes = expectedBytes
        } else {
            self.expectedBytes = nil
        }
    }

    public var fraction: Double? {
        guard let total = expectedBytes, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(bytesReceived) / Double(total)))
    }

    public var percent: Int? {
        fraction.map { Int(($0 * 100).rounded()) }
    }

    public var formattedSummary: String {
        let got = Self.formatBytes(bytesReceived)
        if let total = expectedBytes, total > 0, let pct = percent {
            return "\(pct)% · \(got) / \(Self.formatBytes(total))"
        }
        return got
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        if clamped < 1_000_000 {
            return String(format: "%.0f KB", Double(clamped) / 1_000.0)
        }
        return String(format: "%.1f MB", Double(clamped) / 1_000_000.0)
    }
}

/// Timeout, stall-detection, and retry thresholds for file downloads.
/// Mirrors curl's `--connect-timeout 20 --speed-limit 1024 --speed-time 25 --max-time 240`
/// while running natively on `URLSession` (respecting macOS system proxies, reporting live progress,
/// and supporting instant cancellation).
public struct DownloadPolicy: Equatable, Sendable {
    public var connectTimeout: TimeInterval
    public var stallTimeout: TimeInterval
    public var minBytesPerSecond: Int64
    public var maxTotalTimeout: TimeInterval
    public var maxRetries: Int
    public var maxStallRetries: Int
    public var retryDelay: TimeInterval
    public var watchdogInterval: TimeInterval

    public init(
        connectTimeout: TimeInterval = 20,
        stallTimeout: TimeInterval = 25,
        minBytesPerSecond: Int64 = 1024,
        maxTotalTimeout: TimeInterval = 240,
        maxRetries: Int = 2,
        maxStallRetries: Int = 1,
        retryDelay: TimeInterval = 1.0,
        watchdogInterval: TimeInterval = 1.0
    ) {
        self.connectTimeout = connectTimeout
        self.stallTimeout = stallTimeout
        self.minBytesPerSecond = minBytesPerSecond
        self.maxTotalTimeout = maxTotalTimeout
        self.maxRetries = maxRetries
        self.maxStallRetries = maxStallRetries
        self.retryDelay = retryDelay
        self.watchdogInterval = watchdogInterval
    }

    public static let defaultArchive = DownloadPolicy()
    public static let smallMetadata = DownloadPolicy(
        connectTimeout: 20,
        stallTimeout: 20,
        minBytesPerSecond: 256,
        maxTotalTimeout: 60,
        maxRetries: 2,
        maxStallRetries: 1
    )
}

/// Thread-safe cancellation token shared between UI controls and `NetworkDownloader`.
public final class DownloadCancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var handlers: [UUID: @Sendable () -> Void] = [:]

    public init() {}

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        let toRun: [@Sendable () -> Void]
        lock.lock()
        if cancelled {
            lock.unlock()
            return
        }
        cancelled = true
        toRun = Array(handlers.values)
        handlers.removeAll()
        lock.unlock()
        for fn in toRun { fn() }
    }

    @discardableResult
    public func onCancel(_ handler: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        var runImmediately = false
        lock.lock()
        if cancelled {
            runImmediately = true
        } else {
            handlers[id] = handler
        }
        lock.unlock()
        if runImmediately { handler() }
        return id
    }

    public func removeHandler(_ id: UUID) {
        lock.lock()
        handlers.removeValue(forKey: id)
        lock.unlock()
    }
}

public enum DownloadError: Error, Equatable, CustomStringConvertible {
    case cancelled
    case stalled(seconds: Int)
    case timedOut(seconds: Int)
    case httpError(Int)
    case networkError(String)

    public var isTimeoutOrStall: Bool {
        switch self {
        case .stalled, .timedOut: return true
        default: return false
        }
    }

    public var description: String {
        switch self {
        case .cancelled:
            return L("Download cancelled. Nothing was changed.")
        case .stalled(let s):
            return L("Download stalled (no progress for %lds)", s)
        case .timedOut(let s):
            return L("Download timed out (%lds)", s)
        case .httpError(let code):
            return "HTTP \(code)"
        case .networkError(let why):
            return why
        }
    }
}

/// Native `URLSession`-based downloader with connect timeout, stall watchdog, total deadline,
/// live progress reporting, and immediate cancellation.
public enum NetworkDownloader {
    public static func downloadFile(
        from url: URL,
        to destination: URL,
        expectedSizeHint: Int64? = nil,
        policy: DownloadPolicy = .defaultArchive,
        cancelToken: DownloadCancelToken? = nil,
        protocolClasses: [AnyClass]? = nil,
        onProgress: (@Sendable (DownloadProgress) -> Void)? = nil,
        onRetry: (@Sendable (Int, Int, String) -> Void)? = nil
    ) async throws {
        let token = cancelToken ?? DownloadCancelToken()
        let overallDeadline = Date().addingTimeInterval(policy.maxTotalTimeout)
        var stallRetriesUsed = 0

        for attempt in 0...max(0, policy.maxRetries) {
            if token.isCancelled || Task.isCancelled {
                token.cancel()
                throw DownloadError.cancelled
            }
            let remaining = overallDeadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw DownloadError.timedOut(seconds: Int(ceil(policy.maxTotalTimeout)))
            }

            var attemptPolicy = policy
            attemptPolicy.maxTotalTimeout = remaining
            attemptPolicy.connectTimeout = min(policy.connectTimeout, remaining)

            do {
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                        startSingleAttempt(
                            from: url,
                            to: destination,
                            expectedSizeHint: expectedSizeHint,
                            policy: attemptPolicy,
                            cancelToken: token,
                            protocolClasses: protocolClasses,
                            onProgress: onProgress
                        ) { result in
                            cont.resume(with: result)
                        }
                    }
                } onCancel: {
                    token.cancel()
                }
                return
            } catch let err as DownloadError {
                guard shouldRetry(
                    error: err,
                    attempt: attempt,
                    policy: policy,
                    stallRetriesUsed: &stallRetriesUsed,
                    overallDeadline: overallDeadline,
                    token: token
                ) else {
                    throw err
                }
                onRetry?(attempt + 2, policy.maxRetries + 1, err.description)
                try await sleepInterruptible(seconds: policy.retryDelay, token: token)
            }
        }
    }

    public static func downloadFileSync(
        from url: URL,
        to destination: URL,
        expectedSizeHint: Int64? = nil,
        policy: DownloadPolicy = .defaultArchive,
        cancelToken: DownloadCancelToken? = nil,
        protocolClasses: [AnyClass]? = nil,
        onProgress: (@Sendable (DownloadProgress) -> Void)? = nil,
        onRetry: (@Sendable (Int, Int, String) -> Void)? = nil
    ) throws {
        let token = cancelToken ?? DownloadCancelToken()
        let overallDeadline = Date().addingTimeInterval(policy.maxTotalTimeout)
        var stallRetriesUsed = 0

        for attempt in 0...max(0, policy.maxRetries) {
            if token.isCancelled { throw DownloadError.cancelled }
            let remaining = overallDeadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw DownloadError.timedOut(seconds: Int(ceil(policy.maxTotalTimeout)))
            }

            var attemptPolicy = policy
            attemptPolicy.maxTotalTimeout = remaining
            attemptPolicy.connectTimeout = min(policy.connectTimeout, remaining)

            let sem = DispatchSemaphore(value: 0)
            let box = SyncResultBox()
            startSingleAttempt(
                from: url,
                to: destination,
                expectedSizeHint: expectedSizeHint,
                policy: attemptPolicy,
                cancelToken: token,
                protocolClasses: protocolClasses,
                onProgress: onProgress
            ) { result in
                box.result = result
                sem.signal()
            }
            sem.wait()

            switch box.result {
            case .success:
                return
            case .failure(let err):
                guard shouldRetry(
                    error: err,
                    attempt: attempt,
                    policy: policy,
                    stallRetriesUsed: &stallRetriesUsed,
                    overallDeadline: overallDeadline,
                    token: token
                ) else {
                    throw err
                }
                onRetry?(attempt + 2, policy.maxRetries + 1, err.description)
                try sleepInterruptibleSync(seconds: policy.retryDelay, token: token)
            }
        }
    }

    private static func shouldRetry(
        error: DownloadError,
        attempt: Int,
        policy: DownloadPolicy,
        stallRetriesUsed: inout Int,
        overallDeadline: Date,
        token: DownloadCancelToken
    ) -> Bool {
        if token.isCancelled { return false }
        guard attempt < policy.maxRetries else { return false }
        let minTimeForRetry = min(policy.retryDelay + 1.0, policy.maxTotalTimeout * 0.25)
        guard overallDeadline.timeIntervalSinceNow > minTimeForRetry else { return false }

        switch error {
        case .cancelled, .timedOut:
            return false
        case .stalled:
            guard stallRetriesUsed < policy.maxStallRetries else { return false }
            stallRetriesUsed += 1
            return true
        case .httpError(let code):
            return code == 429 || (500..<600).contains(code)
        case .networkError:
            return true
        }
    }

    private static func sleepInterruptible(seconds: TimeInterval, token: DownloadCancelToken) async throws {
        guard seconds > 0 else { return }
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if token.isCancelled || Task.isCancelled {
                token.cancel()
                throw DownloadError.cancelled
            }
            let slice = min(0.05, max(0.0, deadline.timeIntervalSinceNow))
            if slice <= 0 { break }
            try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
        }
        if token.isCancelled || Task.isCancelled {
            token.cancel()
            throw DownloadError.cancelled
        }
    }

    private static func sleepInterruptibleSync(seconds: TimeInterval, token: DownloadCancelToken) throws {
        guard seconds > 0 else { return }
        let sem = DispatchSemaphore(value: 0)
        let handlerID = token.onCancel { sem.signal() }
        defer { token.removeHandler(handlerID) }
        _ = sem.wait(timeout: .now() + seconds)
        if token.isCancelled { throw DownloadError.cancelled }
    }

    private static func startSingleAttempt(
        from url: URL,
        to destination: URL,
        expectedSizeHint: Int64?,
        policy: DownloadPolicy,
        cancelToken: DownloadCancelToken,
        protocolClasses: [AnyClass]?,
        onProgress: (@Sendable (DownloadProgress) -> Void)?,
        completion: @escaping @Sendable (Result<Void, DownloadError>) -> Void
    ) {
        if cancelToken.isCancelled {
            completion(.failure(.cancelled))
            return
        }

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = max(0.2, policy.connectTimeout)
        config.timeoutIntervalForResource = max(0.2, policy.maxTotalTimeout)
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = [
            "User-Agent": "ThinkBookToolbox/\(Updater.currentVersion)"
        ]
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }

        let delegate = SingleAttemptDelegate(
            destination: destination,
            expectedSizeHint: expectedSizeHint,
            policy: policy,
            cancelToken: cancelToken,
            onProgress: onProgress,
            completion: completion
        )
        let queue = OperationQueue()
        queue.name = "local.thinkbook.Toolbox.downloader"
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)

        var req = URLRequest(url: url)
        req.timeoutInterval = max(0.2, policy.connectTimeout)
        req.cachePolicy = .reloadIgnoringLocalCacheData

        let task = session.downloadTask(with: req)
        delegate.start(session: session, task: task)
    }
}

private final class SyncResultBox: @unchecked Sendable {
    var result: Result<Void, DownloadError> = .failure(.networkError("incomplete"))
}

private final class SingleAttemptDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedSizeHint: Int64?
    private let policy: DownloadPolicy
    private let cancelToken: DownloadCancelToken
    private let onProgress: (@Sendable (DownloadProgress) -> Void)?
    private let completion: @Sendable (Result<Void, DownloadError>) -> Void

    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var watchdog: DispatchSourceTimer?
    private var cancelHandlerID: UUID?

    private var finished = false
    private var didMoveFile = false
    private var recordedError: DownloadError?

    private var startTime = Date()
    private var lastSampleTime = Date()
    private var lastSampleBytes: Int64 = 0
    private var currentBytes: Int64 = 0
    private var knownExpectedBytes: Int64?
    private var belowLimitSince: Date?
    private var lastProgressEmit = Date.distantPast
    private var lastProgressPercent: Int = -1

    init(
        destination: URL,
        expectedSizeHint: Int64?,
        policy: DownloadPolicy,
        cancelToken: DownloadCancelToken,
        onProgress: (@Sendable (DownloadProgress) -> Void)?,
        completion: @escaping @Sendable (Result<Void, DownloadError>) -> Void
    ) {
        self.destination = destination
        self.expectedSizeHint = (expectedSizeHint ?? 0) > 0 ? expectedSizeHint : nil
        self.knownExpectedBytes = self.expectedSizeHint
        self.policy = policy
        self.cancelToken = cancelToken
        self.onProgress = onProgress
        self.completion = completion
    }

    func start(session: URLSession, task: URLSessionDownloadTask) {
        let now = Date()
        lock.lock()
        self.session = session
        self.task = task
        self.startTime = now
        self.lastSampleTime = now
        self.lastSampleBytes = 0
        self.currentBytes = 0
        self.belowLimitSince = nil

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let intervalMs = max(20, Int((policy.watchdogInterval * 1000).rounded()))
        timer.schedule(deadline: .now() + .milliseconds(intervalMs), repeating: .milliseconds(intervalMs))
        timer.setEventHandler { [weak self] in
            self?.tickWatchdog()
        }
        self.watchdog = timer
        lock.unlock()

        let id = cancelToken.onCancel { [weak self] in
            self?.finish(.failure(.cancelled))
        }
        lock.lock()
        if finished {
            lock.unlock()
            cancelToken.removeHandler(id)
            return
        }
        self.cancelHandlerID = id
        lock.unlock()

        onProgress?(DownloadProgress(bytesReceived: 0, expectedBytes: knownExpectedBytes))
        timer.resume()
        task.resume()
    }

    private func tickWatchdog() {
        let now = Date()
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        if cancelToken.isCancelled {
            lock.unlock()
            finish(.failure(.cancelled))
            return
        }
        if now.timeIntervalSince(startTime) >= policy.maxTotalTimeout {
            let secs = max(1, Int(ceil(policy.maxTotalTimeout)))
            lock.unlock()
            finish(.failure(.timedOut(seconds: secs)))
            return
        }

        let dt = now.timeIntervalSince(lastSampleTime)
        let delta = currentBytes - lastSampleBytes
        lastSampleTime = now
        lastSampleBytes = currentBytes

        let rate = dt > 0 ? Double(delta) / dt : 0
        if rate < Double(policy.minBytesPerSecond) {
            if belowLimitSince == nil {
                belowLimitSince = now.addingTimeInterval(-dt)
            }
            if let since = belowLimitSince, now.timeIntervalSince(since) >= policy.stallTimeout {
                let secs = max(1, Int(ceil(policy.stallTimeout)))
                lock.unlock()
                finish(.failure(.stalled(seconds: secs)))
                return
            }
        } else {
            belowLimitSince = nil
        }
        lock.unlock()
    }

    private func finish(_ result: Result<Void, DownloadError>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        let activeTask = task
        let activeSession = session
        let activeWatchdog = watchdog
        let handlerID = cancelHandlerID
        task = nil
        session = nil
        watchdog = nil
        cancelHandlerID = nil
        lock.unlock()

        activeWatchdog?.cancel()
        if let handlerID {
            cancelToken.removeHandler(handlerID)
        }

        switch result {
        case .success:
            activeSession?.finishTasksAndInvalidate()
        case .failure:
            activeTask?.cancel()
            activeSession?.invalidateAndCancel()
        }
        completion(result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        var progressToEmit: DownloadProgress?
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        currentBytes = totalBytesWritten
        if totalBytesExpectedToWrite > 0 {
            knownExpectedBytes = totalBytesExpectedToWrite
        }
        let prog = DownloadProgress(bytesReceived: totalBytesWritten, expectedBytes: knownExpectedBytes)
        let pct = prog.percent ?? -1
        if now.timeIntervalSince(lastProgressEmit) >= 0.12 || pct != lastProgressPercent {
            lastProgressEmit = now
            lastProgressPercent = pct
            progressToEmit = prog
        }
        lock.unlock()

        if let progressToEmit {
            onProgress?(progressToEmit)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        lock.unlock()

        if let http = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(http.statusCode) {
            lock.lock()
            recordedError = .httpError(http.statusCode)
            lock.unlock()
            return
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            let finalSize = ((try? fm.attributesOfItem(atPath: destination.path)[.size]) as? NSNumber)?.int64Value
            lock.lock()
            didMoveFile = true
            let total = finalSize ?? max(currentBytes, knownExpectedBytes ?? 0)
            currentBytes = total
            if total > 0 { knownExpectedBytes = total }
            lock.unlock()
            if total > 0 {
                onProgress?(DownloadProgress(bytesReceived: total, expectedBytes: total))
            }
        } catch {
            lock.lock()
            recordedError = .networkError(error.localizedDescription)
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let alreadyFinished = finished
        let moved = didMoveFile
        let recErr = recordedError
        lock.unlock()
        guard !alreadyFinished else { return }

        if let err = error as NSError? {
            if cancelToken.isCancelled || (err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled) {
                finish(.failure(.cancelled))
            } else if err.domain == NSURLErrorDomain && err.code == NSURLErrorTimedOut {
                finish(.failure(.timedOut(seconds: max(1, Int(ceil(policy.connectTimeout))))))
            } else {
                finish(.failure(.networkError(err.localizedDescription)))
            }
            return
        }

        if let recErr {
            finish(.failure(recErr))
        } else if moved {
            finish(.success(()))
        } else if let http = task.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            finish(.failure(.httpError(http.statusCode)))
        } else {
            finish(.failure(.networkError("Download finished without writing file")))
        }
    }
}
