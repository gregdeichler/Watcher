import Foundation

@main struct AccessLogTests {
    enum Failure: Error { case check(String) }
    func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        if try !value() { throw Failure.check("line \(line)") }
    }
    static func main() throws {
        let suite = Self()
        let entry = #"127.0.0.1 - - [13/Dec/2026:10:24:00 -0500] "POST /v1/chat/completions HTTP/1.1" 201 200 "-" "Test""#
        try suite.check(AccessParser().parse(entry[...])?.status == 201)
        try suite.check(AccessParser().parse(entry.replacingOccurrences(of:"POST",with:"GET")[...]) == nil)
        let url = Inventory.origin("http://localhost:8080/v1")!
        try suite.check(url.absoluteString == "http://localhost:8080")
        for bad in ["http://user:x@localhost:8000","http://localhost:1234/?key=bad","file:///tmp/file","https://localhost/secret"] {
            try suite.check(Inventory.origin(bad) == nil)
        }
        let native = Data(#"{"models":[{"key":"m1","loaded_instances":[{}]},{"key":"m2","loaded_instances":[]}]}"#.utf8)
        let ids = Data(#"{"data":[{"id":"m3"}]}"#.utf8)
        try suite.check(Inventory.parse(native, origin:url, native:true)?.models.map(\.loaded) == [true,false])
        let catalog = Inventory.parse(ids, origin:url, native:false)
        try suite.check(catalog?.models.first?.name == "m3" && catalog?.models.first?.loaded == nil)
        print("Combined log and runtime evidence checks passed")
        try suite.testParserExcludesHealthAndAdministrativeRoutes()
        try suite.testPartialLineAndRestartDoNotDoubleCount()
        try suite.testRotationAndMissingLogRecovery()
        try suite.testOversizedLineAndRetentionStayBounded()
        try suite.testConcurrentDashboardInputsStayBounded()
        try suite.testCorruptStateRecoversAndTracksLogCoverage()
        #if os(macOS)
        try suite.testHardwareSample()
        print("7 regression tests passed (including live macOS metrics)")
        #else
        print("6 regression tests passed")
        #endif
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
    func testCorruptStateRecoversAndTracksLogCoverage() throws {
        try space { log, state in
            try Data("not json".utf8).write(to: state)
            try Data(line("GET", "/api/ps").utf8).write(to: log)
            let reader = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            let sample = try reader.refresh(now: now)
            try check(sample.sourceAvailable)
            try check(sample.usage.earliestLogRecord == now)
            try check(totals(sample).0 == 0)
            try check(sample.usage.limitedHistory)
            try check(FileManager.default.fileExists(atPath: state.appendingPathExtension("corrupt").path))
        }
    }

    func testConcurrentDashboardInputsStayBounded() throws {
        // Feed many batches through one long-lived reader. Counts survive restarts
        // while retained state remains a tiny hourly aggregate, not a raw log.
        try space { log, state in
            try Data().write(to: log)
            let reader = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            let row = line()
            let noise = line("GET", "/api/ps")
            for index in 0..<180 {
                try append(String(repeating: row + noise, count: 30), to: log)
                let value = try reader.refresh(now: now)
                try check(totals(value).0 == (index + 1) * 30)
                try check(value.usage.hours.count == 1)
            }
            let bytes = try Data(contentsOf: state).count
            try check(bytes < 2048)
            let restarted = try AccessLogReader(logURL: log, stateURL: state, timeZone: tz)
            try check(totals(try restarted.refresh(now: now)).0 == 5400)
        }
    }

    #if os(macOS)
    func testHardwareSample() throws {
        let sampler = HardwareSampler()
        let first = sampler.collect()
        try check(first.cpu == nil && first.cpuCores.isEmpty)
        Thread.sleep(forTimeInterval: 0.3)
        let next = sampler.collect()
        if let cpu = next.cpu {
            try check(cpu.isFinite && (0...100).contains(cpu))
            try check(!next.cpuCores.isEmpty)
            try check(next.cpuCores.allSatisfy { $0.isFinite && (0...100).contains($0) })
        }
        if let gpu = next.gpu { try check(gpu.isFinite && (0...100).contains(gpu)) }
        let physical = ProcessInfo.processInfo.physicalMemory
        try check(next.memoryTotalBytes == physical)
        try check((next.memoryUsedBytes ?? 0) > 0)
        try check((next.memoryUsedBytes ?? UInt64.max) <= physical)
        try check(next.swapUsedBytes != nil)
        try check(next.pressure != "Unavailable")
        try check(next.thermal != "Unavailable")
        try check(next.powerWatts == nil && next.gpuMHz == nil)
        print("Telemetry: CPU \(next.cpu != nil), GPU \(next.gpu != nil), RAM \(next.memoryUsedBytes != nil), swap \(next.swapUsedBytes != nil)")
    }
    #endif

}
