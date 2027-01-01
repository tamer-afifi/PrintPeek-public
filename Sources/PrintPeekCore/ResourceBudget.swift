import Foundation

/// A synchronous, cooperative monotonic work budget. Never propagate across an async suspension.
/// Native framework calls cannot be forcibly interrupted; callers must bound inputs as well.
public enum ResourceBudget {
    private static let key = "PrintPeek.ResourceDeadline"
    public static func withDeadline<T>(seconds: Double, _ body: () throws -> T) throws -> T {
        guard seconds.isFinite, seconds >= 0 else { throw PreviewError.deadline }
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[key]
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        dictionary[key] = min((previous as? Double) ?? deadline, deadline)
        defer { if let previous { dictionary[key] = previous } else { dictionary.removeObject(forKey: key) } }
        try check()
        let result = try body()
        try check()
        return result
    }
    public static func check() throws {
        try Task.checkCancellation()
        if let deadline = Thread.current.threadDictionary[key] as? Double,
           ProcessInfo.processInfo.systemUptime >= deadline { throw PreviewError.deadline }
    }
}

/// One active job and a limited number of short-lived waiters. No unbounded queue.
public final class WorkAdmission: @unchecked Sendable {
    private let condition = NSCondition()
    private var busy = false
    private var waiting = 0
    private let maximumWaiters: Int
    public init(maximumWaiters: Int = 15) { self.maximumWaiters = max(0, maximumWaiters) }
    // A locked observation for deterministic admission regression tests.
    var queuedCount: Int { condition.lock(); defer { condition.unlock() }; return waiting }
    public func withSlot<T>(waitSeconds: Double = 0, _ body: () throws -> T) throws -> T {
        try ResourceBudget.check()
        condition.lock()
        do {
            defer { condition.unlock() }
            if busy {
                guard waitSeconds.isFinite, waitSeconds > 0, waiting < maximumWaiters else {
                    throw PreviewError.busy
                }
                waiting += 1
                defer { waiting -= 1 }
                let end = ProcessInfo.processInfo.systemUptime + waitSeconds
                while busy {
                    try ResourceBudget.check()
                    let remaining = end - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { throw PreviewError.busy }
                    _ = condition.wait(until: Date(timeIntervalSinceNow: min(remaining, 0.05)))
                }
                try ResourceBudget.check()
                guard ProcessInfo.processInfo.systemUptime < end else { throw PreviewError.busy }
            }
            try ResourceBudget.check()
            busy = true
        }
        defer { condition.lock(); busy = false; condition.broadcast(); condition.unlock() }
        try ResourceBudget.check()
        return try body()
    }
}

/// Shared gate for interactive/automatic core work in a preview process.
enum PreviewWork {
    static let admission = WorkAdmission()
    static let thumbnailToolpathAdmission = WorkAdmission()
    static func perform<T>(_ body: () throws -> T) throws -> T {
        try perform(on: admission, body)
    }
    static func thumbnailToolpath<T>(_ body: () throws -> T) throws -> T {
        try perform(on: thumbnailToolpathAdmission, body)
    }
    private static func perform<T>(on gate: WorkAdmission, _ body: () throws -> T) throws -> T {
        try ResourceBudget.withDeadline(seconds: 6) {
            try gate.withSlot(waitSeconds: 1) {
                try ResourceBudget.withDeadline(seconds: 5, body)
            }
        }
    }
}

// Independent lanes: slow toolpath work cannot occupy image or mesh admission.
final class ThumbnailWork: @unchecked Sendable {
    private let images = WorkAdmission()
    private let generated = WorkAdmission(maximumWaiters: 15)
    private let toolpaths = WorkAdmission(maximumWaiters: 15)
    var queuedMeshes: Int { generated.queuedCount }
    var queuedToolpaths: Int { toolpaths.queuedCount }
    func embedded<T>(_ body: () throws -> T) throws -> T {
        try images.withSlot(waitSeconds: 1.5) { try ResourceBudget.withDeadline(seconds: 3, body) }
    }
    func toolpath<T>(_ body: () throws -> T) throws -> T {
        try toolpaths.withSlot(waitSeconds: 1.5) { try ResourceBudget.withDeadline(seconds: 1, body) }
    }
    func fallback<T>(_ body: () throws -> T) throws -> T {
        try generated.withSlot(waitSeconds: 1.5) { try ResourceBudget.withDeadline(seconds: 1, body) }
    }
}
