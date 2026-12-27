import XCTest
@testable import ThinkBookKit

private final class MockDownloadProtocol: URLProtocol, @unchecked Sendable {
    enum Mode {
        case chunks([Data], delayMs: Int, expectedLength: Int64)
        case stallAfterInitial(Data, expectedLength: Int64)
        case slowTrickle(chunkSize: Int, intervalMs: Int, expectedLength: Int64)
        case failThenSucceed(failStatus: Int, body: Data)
        case status(Int)
    }

    static let lock = NSLock()
    static var routes: [String: Mode] = [:]
    static var attemptCounts: [String: Int] = [:]

    private let stopLock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let path = url.path
        Self.lock.lock()
        let mode = Self.routes[path]
        let count = (Self.attemptCounts[path] ?? 0) + 1
        Self.attemptCounts[path] = count
        Self.lock.unlock()

        guard let mode else {
            sendStatus(404, url: url)
            return
        }

        switch mode {
        case .status(let code):
            sendStatus(code, url: url)

        case .failThenSucceed(let failStatus, let body):
            if count == 1 {
                sendStatus(failStatus, url: url)
            } else {
                let resp = HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(body.count)"]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }

        case .chunks(let chunks, let delayMs, let expected):
            let resp = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(expected)"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                for c in chunks {
                    if self.isStopped { return }
                    self.client?.urlProtocol(self, didLoad: c)
                    if delayMs > 0 { usleep(useconds_t(delayMs * 1000)) }
                }
                if !self.isStopped {
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }

        case .stallAfterInitial(let initial, let expected):
            let resp = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(expected)"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !initial.isEmpty {
                client?.urlProtocol(self, didLoad: initial)
            }
            // Deliberately never call didFinishLoading -> simulates mid-stream CDN hang.

        case .slowTrickle(let chunkSize, let intervalMs, let expected):
            let resp = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(expected)"]
            )!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            let chunk = Data(repeating: 0x41, count: chunkSize)
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self else { return }
                while !self.isStopped {
                    self.client?.urlProtocol(self, didLoad: chunk)
                    usleep(useconds_t(intervalMs * 1000))
                }
            }
        }
    }

    override func stopLoading() {
        stopLock.lock()
        stopped = true
        stopLock.unlock()
    }

    private var isStopped: Bool {
        stopLock.lock(); defer { stopLock.unlock() }
        return stopped
    }

    private func sendStatus(_ code: Int, url: URL) {
        let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NetworkDownloaderTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockDownloadProtocol.lock.lock()
        MockDownloadProtocol.routes.removeAll()
        MockDownloadProtocol.attemptCounts.removeAll()
        MockDownloadProtocol.lock.unlock()
    }

    func testDownloadProgressFormattingAndVersionBump() {
        let p1 = DownloadProgress(bytesReceived: 12_500_000, expectedBytes: 25_000_000)
        XCTAssertEqual(p1.percent, 50)
        XCTAssertEqual(p1.formattedSummary, "50% · 12.5 MB / 25.0 MB")

        let p2 = DownloadProgress(bytesReceived: 512_000, expectedBytes: nil)
        XCTAssertNil(p2.percent)
        XCTAssertEqual(p2.formattedSummary, "512 KB")

        XCTAssertTrue(Updater.isNewer("3.1.5.1", than: "3.1.5"))
    }

    func testSuccessfulMultiChunkDownloadReportsProgress() throws {
        let chunk = Data(repeating: 0x5A, count: 40_000)
        let chunks = [chunk, chunk, chunk]
        let total = Int64(chunks.reduce(0) { $0 + $1.count })
        MockDownloadProtocol.routes["/ok.zip"] = .chunks(chunks, delayMs: 25, expectedLength: total)

        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("dl-ok-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: dst) }

        final class ProgressLog: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [DownloadProgress] = []
            func append(_ p: DownloadProgress) { lock.lock(); items.append(p); lock.unlock() }
            var last: DownloadProgress? { lock.lock(); defer { lock.unlock() }; return items.last }
        }
        let reported = ProgressLog()
        try NetworkDownloader.downloadFileSync(
            from: URL(string: "https://mock.local/ok.zip")!,
            to: dst,
            policy: DownloadPolicy(connectTimeout: 5, stallTimeout: 5, maxTotalTimeout: 10, maxRetries: 0, watchdogInterval: 0.05),
            protocolClasses: [MockDownloadProtocol.self],
            onProgress: { reported.append($0) }
        )

        let data = try Data(contentsOf: dst)
        XCTAssertEqual(Int64(data.count), total)
        XCTAssertEqual(reported.last?.bytesReceived, total)
        XCTAssertEqual(reported.last?.percent, 100)
    }

    func testStalledDownloadAbortsWithStalledError() {
        MockDownloadProtocol.routes["/stall.zip"] = .stallAfterInitial(Data(repeating: 0x01, count: 512), expectedLength: 20_000_000)

        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("dl-stall-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: dst) }

        let start = Date()
        let policy = DownloadPolicy(
            connectTimeout: 5,
            stallTimeout: 0.35,
            minBytesPerSecond: 1024,
            maxTotalTimeout: 5,
            maxRetries: 0,
            maxStallRetries: 0,
            watchdogInterval: 0.05
        )
        XCTAssertThrowsError(try NetworkDownloader.downloadFileSync(
            from: URL(string: "https://mock.local/stall.zip")!,
            to: dst,
            policy: policy,
            protocolClasses: [MockDownloadProtocol.self]
        )) { err in
            guard case DownloadError.stalled = err else {
                return XCTFail("Expected DownloadError.stalled, got \(err)")
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path))
    }

    func testSlowTrickleHitsMaxTotalTimeout() {
        // 512 bytes every 100ms = 5120 B/s (> 1024 B/s stall threshold), so only maxTotalTimeout stops it.
        MockDownloadProtocol.routes["/trickle.zip"] = .slowTrickle(chunkSize: 512, intervalMs: 100, expectedLength: 50_000_000)

        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("dl-trickle-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: dst) }

        let policy = DownloadPolicy(
            connectTimeout: 5,
            stallTimeout: 5,
            minBytesPerSecond: 1024,
            maxTotalTimeout: 0.45,
            maxRetries: 0,
            watchdogInterval: 0.05
        )
        XCTAssertThrowsError(try NetworkDownloader.downloadFileSync(
            from: URL(string: "https://mock.local/trickle.zip")!,
            to: dst,
            policy: policy,
            protocolClasses: [MockDownloadProtocol.self]
        )) { err in
            guard case DownloadError.timedOut = err else {
                return XCTFail("Expected DownloadError.timedOut, got \(err)")
            }
        }
    }

    func testCancelTokenAbortsDownloadImmediately() {
        MockDownloadProtocol.routes["/cancel.zip"] = .stallAfterInitial(Data(repeating: 0x02, count: 256), expectedLength: 10_000_000)

        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("dl-cancel-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: dst) }

        let token = DownloadCancelToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            token.cancel()
        }

        let start = Date()
        let policy = DownloadPolicy(connectTimeout: 10, stallTimeout: 10, maxTotalTimeout: 10, maxRetries: 1, watchdogInterval: 0.05)
        XCTAssertThrowsError(try NetworkDownloader.downloadFileSync(
            from: URL(string: "https://mock.local/cancel.zip")!,
            to: dst,
            policy: policy,
            cancelToken: token,
            protocolClasses: [MockDownloadProtocol.self]
        )) { err in
            XCTAssertEqual(err as? DownloadError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.path))
    }

    func testTransient503RetriesAnd404DoesNotRetry() throws {
        let payload = Data("recovered-archive".utf8)
        MockDownloadProtocol.routes["/flaky.zip"] = .failThenSucceed(failStatus: 503, body: payload)
        MockDownloadProtocol.routes["/missing.zip"] = .status(404)

        let dst = FileManager.default.temporaryDirectory.appendingPathComponent("dl-flaky-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: dst) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let retried = Counter()
        let policy = DownloadPolicy(connectTimeout: 5, stallTimeout: 5, maxTotalTimeout: 10, maxRetries: 2, retryDelay: 0.05, watchdogInterval: 0.05)
        try NetworkDownloader.downloadFileSync(
            from: URL(string: "https://mock.local/flaky.zip")!,
            to: dst,
            policy: policy,
            protocolClasses: [MockDownloadProtocol.self],
            onRetry: { _, _, _ in retried.inc() }
        )
        XCTAssertEqual(retried.count, 1)
        XCTAssertEqual(try Data(contentsOf: dst), payload)

        let dst404 = FileManager.default.temporaryDirectory.appendingPathComponent("dl-404-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: dst404) }
        XCTAssertThrowsError(try NetworkDownloader.downloadFileSync(
            from: URL(string: "https://mock.local/missing.zip")!,
            to: dst404,
            policy: policy,
            protocolClasses: [MockDownloadProtocol.self]
        )) { err in
            XCTAssertEqual(err as? DownloadError, .httpError(404))
        }
        XCTAssertEqual(MockDownloadProtocol.attemptCounts["/missing.zip"], 1)
    }
}
