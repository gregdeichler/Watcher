import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct AccessEvent: Equatable {
    public let date: Date
    public let status: Int
}

public final class AccessParser {
    private let routes: Set<String> = [
        "/api/generate", "/api/chat", "/api/embed", "/api/embeddings",
        "/v1/chat/completions", "/v1/completions", "/v1/embeddings",
        "/v1/responses", "/v1/messages"
    ]
    private let combinedClock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "dd/MMM/yyyy:HH:mm:ss Z"
        f.isLenient = false
        return f
    }()
    private let clock: DateFormatter
    public init(timeZone: TimeZone = .current) {
        clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = Calendar(identifier: .gregorian)
        clock.timeZone = timeZone
        clock.dateFormat = "yyyy/MM/dd - HH:mm:ss"
        clock.isLenient = false
    }
    public func timestamp(_ line: Substring) -> Date? {
        guard line.hasPrefix("[GIN]"), let divider = line.firstIndex(of: "|") else { return nil }
        return clock.date(from: line[..<divider].dropFirst(5).trimmingCharacters(in: .whitespaces))
    }

    public func parse(_ line: Substring) -> AccessEvent? {
        guard line.hasPrefix("[GIN]") else {
            // Strict Common/Combined Log Format. Ignore client, referrer and agent.
            let fields = line.split(separator: "\"", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count >= 3, let start = fields[0].firstIndex(of: "["),
                  let end = fields[0].lastIndex(of: "]"), start < end,
                  fields[0][..<start].split(separator:" ").count == 3 else { return nil }
            let req = fields[1].split(separator: " ")
            guard req.count == 3, req[0] == "POST", req[2].hasPrefix("HTTP/"),
                  let route = req[1].split(separator:"?", maxSplits:1).first,
                  routes.contains(String(route)),
                  let code = fields[2].split(separator:" ").first.flatMap({ Int($0) }),
                  (200...599).contains(code),
                  let date = combinedClock.date(from:String(fields[0][fields[0].index(after:start)..<end])) else { return nil }
            return AccessEvent(date:date, status:code)
        }
        let parts = line.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 5 else { return nil }
        let request = parts[4].split(whereSeparator: \.isWhitespace)
        guard request.count == 2, request[0] == "POST" else { return nil }
        let quoted = request[1]
        guard quoted.first == "\"", quoted.last == "\"", quoted.count >= 2 else { return nil }
        let target = quoted.dropFirst().dropLast().split(separator: "?", maxSplits: 1).first
        guard let target, routes.contains(String(target)),
              let status = Int(parts[1].trimmingCharacters(in: .whitespaces)), (200...599).contains(status),
              let date = timestamp(line) else { return nil }
        return AccessEvent(date: date, status: status)
    }
}

public struct Hour: Codable, Equatable {
    public var completed = 0
    public var failed = 0
    public init() {}
}

public struct UsageSnapshot: Codable, Equatable {
    public var hours: [Int64: Hour] = [:]
    public var last: Date? = nil
    public var limitedHistory = false
    public var earliestLogRecord: Date? = nil
    public init() {}
    public static func hourKey(_ date: Date) -> Int64 {
        Int64(floor(date.timeIntervalSince1970 / 3600))
    }
    mutating func add(_ event: AccessEvent, now: Date) {
        guard event.date >= now.addingTimeInterval(-31 * 86400),
              event.date <= now.addingTimeInterval(120) else { return }
        let key = Self.hourKey(event.date)
        if event.status < 300 {
            hours[key, default: Hour()].completed += 1
            last = max(last ?? .distantPast, event.date)
        } else if event.status >= 400 {
            hours[key, default: Hour()].failed += 1
        }
    }
    mutating func prune(now: Date) {
        let limit = Self.hourKey(now.addingTimeInterval(-31 * 86400))
        hours = hours.filter { $0.key >= limit && $0.key <= Self.hourKey(now) + 1 }
        if let value = last, Self.hourKey(value) < limit { last = nil }
        if let value = earliestLogRecord, Self.hourKey(value) < limit {
            earliestLogRecord = Date(timeIntervalSince1970: Double(limit) * 3600)
        }
    }
}

private struct Cursor: Codable, Equatable {
    var device: UInt64
    var inode: UInt64
    var offset: UInt64
    var droppingPartial: Bool
}

private struct State: Codable, Equatable {
    var logPath: String
    var cursor: Cursor?
    var usage = UsageSnapshot()
}

public struct Refresh {
    public let usage: UsageSnapshot
    public let sourceAvailable: Bool
    public let catchingUp: Bool
}

/// Use on one background serial executor only. Raw lines never leave this reader.
public final class AccessLogReader {
    public let logURL: URL
    private let stateURL: URL
    private let parser: AccessParser
    private var state: State
    private let backfill = UInt64(4 * 1024 * 1024)
    private let chunk = 128 * 1024

    public init(logURL: URL, stateURL: URL, timeZone: TimeZone = .current) throws {
        self.logURL = logURL.standardizedFileURL
        self.stateURL = stateURL
        parser = AccessParser(timeZone: timeZone)
        if FileManager.default.fileExists(atPath: stateURL.path) {
            let data = try Data(contentsOf: stateURL)
            do {
                let saved = try JSONDecoder().decode(State.self, from: data)
                state = saved.logPath == self.logURL.path ? saved : State(logPath: self.logURL.path)
            } catch is DecodingError {
                // Keep one private recovery copy; do not allow corrupt state to
                // block monitoring forever. Rebuild from bounded live backfill.
                let backup = stateURL.appendingPathExtension("corrupt")
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try FileManager.default.copyItem(at: stateURL, to: backup)
                }
                state = State(logPath: self.logURL.path)
                state.usage.limitedHistory = true
            }
        } else {
            state = State(logPath: self.logURL.path)
        }
    }

    public func refresh(now: Date = Date()) throws -> Refresh {
        var next = state
        next.usage.prune(now: now)
        guard FileManager.default.fileExists(atPath: logURL.path) else {
            return Refresh(usage: next.usage, sourceAvailable: false, catchingUp: false)
        }
        let fd = open(logURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var meta = stat()
        guard fstat(fd, &meta) == 0, (meta.st_mode & S_IFMT) == S_IFREG,
              meta.st_size >= 0 else { throw CocoaError(.fileReadUnknown) }
        let device = UInt64(truncatingIfNeeded: meta.st_dev)
        let inode = UInt64(truncatingIfNeeded: meta.st_ino)
        let length = UInt64(meta.st_size)
        var c: Cursor
        if let before = next.cursor,
           before.device == device, before.inode == inode, before.offset <= length {
            c = before
        } else {
            let start = next.cursor == nil && length > backfill ? length - backfill : 0
            next.usage.limitedHistory = next.usage.limitedHistory || start > 0 || next.cursor != nil
            c = Cursor(device: device, inode: inode, offset: start, droppingPartial: start > 0)
        }

        // Bound both transient bytes and amount of work per refresh. Leave a partial
        // final record on disk, not in application state.
        for _ in 0..<8 where c.offset < length {
            try file.seek(toOffset: c.offset)
            let bytes = try file.read(upToCount: chunk) ?? Data()
            guard !bytes.isEmpty else { break }
            if let end = bytes.lastIndex(of: 10) {
                let completeEnd = end + 1
                var complete = bytes.prefix(completeEnd)
                if c.droppingPartial, let first = complete.firstIndex(of: 10) {
                    complete = complete.suffix(from: first + 1)
                }
                c.droppingPartial = false
                for line in String(decoding: complete, as: UTF8.self).split(separator: "\n")
                    where line.utf8.count <= 4096 {
                    let event = parser.parse(line)
                    if let seen = event?.date ?? parser.timestamp(line),
                       seen >= now.addingTimeInterval(-31 * 86400), seen <= now.addingTimeInterval(120),
                       next.usage.earliestLogRecord.map({ seen < $0 }) ?? true {
                        next.usage.earliestLogRecord = seen
                    }
                    if let event { next.usage.add(event, now: now) }
                }
                c.offset += UInt64(completeEnd)
            } else if bytes.count >= chunk {
                c.offset += UInt64(bytes.count)
                c.droppingPartial = true
            } else {
                break
            }
        }
        next.cursor = c
        if next != state {
            try FileManager.default.createDirectory(at: stateURL.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: stateURL, options: .atomic)
            state = next
        }
        return Refresh(usage: next.usage, sourceAvailable: true,
                       catchingUp: length > c.offset && length - c.offset >= UInt64(chunk))
    }
}
