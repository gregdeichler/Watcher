import Foundation

@main struct AccessLogTests {
    enum Failure: Error { case check(String) }
    func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        if try !value() { throw Failure.check("line \(line)") }
    }
    static func main() throws {
        let suite = Self()
        try suite.testParserExcludesHealthAndAdministrativeRoutes()
        try suite.testPartialLineAndRestartDoNotDoubleCount()
        try suite.testRotationAndMissingLogRecovery()
        try suite.testOversizedLineAndRetentionStayBounded()
        print("4 regression tests passed")
        if let path = ProcessInfo.processInfo.environment["WATCHER_SMOKE_LOG"] {
            try suite.space { _, state in
                let reader = try AccessLogReader(logURL: URL(fileURLWithPath: path), stateURL: state)
                let first = try reader.refresh()
                let total = suite.totals(first).0
                try suite.check(first.sourceAvailable && total > 0)
                let second = try AccessLogReader(logURL: URL(fileURLWithPath: path), stateURL: state)
                let reread = suite.totals(try second.refresh()).0
                try suite.check(reread >= total)
                print("Read-only live log replay passed")
            }
        }
    }

    let tz = TimeZone(secondsFromGMT: 0)!
    let now = Date(timeIntervalSince1970: 1_765_024_000)
    func line(_ method: String = "POST", _ route: String = "/api/chat", _ status: Int = 200) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy/MM/dd - HH:mm:ss"
        return "[GIN] \(f.string(from: now)) | \(status) |  2.55s | client | \(method)     \"\(route)\"\n"
    }
    func totals(_ r: Refresh) -> (Int, Int) {
        (r.usage.hours.values.map(\.completed).reduce(0,+), r.usage.hours.values.map(\.failed).reduce(0,+))
    }
    func space(_ body: (URL, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir.appendingPathComponent("server.log"),dir.appendingPathComponent("counts.json"))
    }
    func append(_ string: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(string.utf8))
    }
    func testParserExcludesHealthAndAdministrativeRoutes() throws {
        let parser = AccessParser(timeZone: tz)
        try check((parser.parse(line("GET", "/api/ps").dropLast())) == nil)
        try check((parser.parse(line("POST", "/api/pull").dropLast())) == nil)
        try check((parser.parse("prompt: private content")) == nil)
        try check((parser.parse(line("POST", "/v1/chat/completions?foo=bar").dropLast())?.date) == now)
        try check((parser.parse(line("POST", "/api/embed", 503).dropLast())?.status) == 503)
    }
    func testPartialLineAndRestartDoNotDoubleCount() throws {
        try space { log, state in
            try Data(line().dropLast().utf8).write(to: log)
            let reader = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            try check((totals(try reader.refresh(now: now)).0) == 0)
            try append("\n" + line("POST", "/api/generate", 503), to: log)
            let first = try reader.refresh(now: now)
            try check((totals(first).0) == 1)
            try check(totals(first).1 == 1)
            let restarted = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            try check((totals(try restarted.refresh(now: now)).0) == 1)
            try check(!(try String(contentsOf: state, encoding: .utf8).contains("client")))
        }
    }
    func testRotationAndMissingLogRecovery() throws {
        try space { log, state in
            let reader = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            try check(!(try reader.refresh(now: now).sourceAvailable))
            try Data(line().utf8).write(to: log)
            try check((totals(try reader.refresh(now: now)).0) == 1)
            try FileManager.default.moveItem(at: log, to: log.appendingPathExtension("old"))
            try check(!(try reader.refresh(now: now).sourceAvailable))
            try Data(line().utf8).write(to: log)
            let read = try reader.refresh(now: now)
            try check((totals(read).0) == 2)
            try check(read.usage.limitedHistory)
        }
    }
    func testOversizedLineAndRetentionStayBounded() throws {
        try space { log, state in
            let reader = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            try Data((String(repeating: "x", count: 280_000) + "\n" + line()).utf8).write(to: log)
            try check((totals(try reader.refresh(now: now)).0) == 1)
            let future = now.addingTimeInterval(35 * 86400)
            try check(totals(try reader.refresh(now: future)).0 == 0)
        }
    }
}
