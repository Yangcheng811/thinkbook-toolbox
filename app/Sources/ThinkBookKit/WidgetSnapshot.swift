import Foundation

// What the desktop widget shows. The app writes it; the widget (a sandboxed extension that
// can't talk to the driver) only reads it. This file is compiled into both, so it must not
// depend on anything else in ThinkBookKit.

public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public var batteryPercent: Int?
    public var charging: Bool?
    public var pluggedIn: Bool?
    public var healthPercent: Int?
    public var temperatureC: Double?
    public var performanceMode: String?      // PerformanceMode.rawValue
    public var conservationMode: Bool?
    public var rapidCharge: Bool?
    public var fnLock: Bool?
    public var speakerTuning: Bool?
    public var speakerProfile: String?       // SpeakerProfile.rawValue
    public var cpuTempC: Int?
    public var gpuTempC: Int?
    public var fan1RPM: Int?
    public var fan2RPM: Int?
    public var updated: Date = .distantPast

    public init() {}

    /// ~/Library/Application Support/ThinkBookToolbox/widget.json in the user's real home
    /// (the widget's own HOME points into its sandbox container).
    public static var url: URL {
        let home = getpwuid(getuid()).flatMap { String(validatingCString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home)
            .appendingPathComponent("Library/Application Support/ThinkBookToolbox/widget.json")
    }

    public static func read() -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return try? d.decode(WidgetSnapshot.self, from: data)
    }

    /// Writes the snapshot if anything but `updated` changed. Returns true when it wrote.
    @discardableResult
    public func write() -> Bool {
        var old = Self.read(); old?.updated = updated
        guard old != self else { return false }
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        guard let data = try? e.encode(self) else { return false }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: Self.url, options: .atomic)) != nil
    }
}

/// Requests the Control Center controls send to the app. Controls run in the sandboxed widget
/// extension, which can't reach the driver, so they post a Darwin notification and the running
/// app does the work (then rewrites the snapshot, which the controls read back).
public enum ToolboxCommand: Equatable, Sendable {
    case setPerformance(String)     // PerformanceMode.rawValue
    case nextPerformance
    case fnLock(Bool)
    case speakerTuning(Bool)

    static let prefix = "local.thinkbook.Toolbox.command."
    static let performanceModes = ["batterySaving", "intelligentCooling", "extremePerformance"]

    public var name: String {
        switch self {
        case .setPerformance(let m): return Self.prefix + "performance." + m
        case .nextPerformance: return Self.prefix + "performance.next"
        case .fnLock(let on): return Self.prefix + "fnLock." + (on ? "on" : "off")
        case .speakerTuning(let on): return Self.prefix + "speakerTuning." + (on ? "on" : "off")
        }
    }

    public static var all: [ToolboxCommand] {
        performanceModes.map { .setPerformance($0) } + [.nextPerformance, .fnLock(true), .fnLock(false),
                                                        .speakerTuning(true), .speakerTuning(false)]
    }

    public func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(name as CFString), nil, nil, true)
    }
}
