import Foundation

private actor FetchProbe {
    var started = Set<Int>()
    var cancelled = Set<Int>()
    func fetch(_ index: Int) async throws -> Data {
        started.insert(index)
        do {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            return Data([UInt8(index)])
        } catch {
            cancelled.insert(index)
            // URLSession cancellation need not arrive as a Swift CancellationError.
            throw URLError(.cancelled)
        }
    }
}

// The first chunk is deliberately gated while later chunks complete. No network or wall-clock
// throughput assumptions: the test controls release order and observes the scheduling invariant.
private actor OrderedFetchProbe {
    private(set) var started: [Int] = []
    private(set) var active = 0
    private(set) var peak = 0
    private(set) var cancelled = Set<Int>()
    private var headReleased = false
    let blocked: Set<Int>
    init(blocked: Set<Int> = [0]) { self.blocked = blocked }
    func releaseHead() { headReleased = true }
    func fetch(_ index: Int) async throws -> Data {
        started.append(index); active += 1; peak = max(peak, active)
        defer { active -= 1 }
        do {
            while blocked.contains(index) && !headReleased {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            return Data([UInt8(index)])
        } catch { cancelled.insert(index); throw URLError(.cancelled) }
    }
}

@main
struct StoreDownloadTests {
    static func checkSteamBuilds() throws {
        let info = KV.parse("""
        "branches" {
          "old" { "buildid" "100" "description" "Earlier version" }
          "public" { "buildid" "200" }
          "private" { "buildid" "300" "pwdrequired" "1" }
          "pc" { "buildid" "400" }
          "invalid" { "buildid" "500" }
        }
        "1" { "config" { "oslist" "macos" } "manifests" {
          "public" { "gid" "101" "size" "3000000000" "download" "2000000000" } "old" "102" "private" "103" "invalid" "0"
        } }
        "2" { "config" { "oslist" "windows" } "manifests" { "pc" "104" } }
        "3" { "config" { "oslist" "macos" } "dlcappid" "90" "manifests" { "public" { "gid" "105" "download" "999" } } }
        "4" { "config" { "oslist" "macos" } "manifests" {
          "public" { "gid" "106" "download" "1500000000" }
          "old" { "gid" "107" "download" "100" }
        } }
        """)
        let options = try SteamStore.macBuilds(in: info)
        precondition(options.map { $0.branch } == ["public", "old"])
        precondition(options[0].name == "Steam build 200")
        precondition(options[0].depots.map { $0.gid } == [101, 105, 106])
        precondition(options[1].name == "Steam build 100 (old)")
        precondition(options[1].depots.map { $0.gid } == [102, 107])
        precondition(options[0].baseDownloadBytes == 3_500_000_000)
        precondition(options[1].baseDownloadBytes == nil) // The legacy manifest has no size.
        let base = SteamStore.selectedDepots(options[0].depots, includeDLC: false)
        precondition(base.map(\.id) == [1, 4], "Base-only excludes embedded DLC")
        let additional = SteamStore.Depot(id: 5, gid: 108, name: "Expansion", dlc: nil, app: Game.steamPhantomLiberty)
        precondition(SteamStore.isDLC(additional))
        precondition(SteamStore.selectedDepots(options[0].depots, includeDLC: false, additional: [additional]).map(\.id) == [1, 4])
        let withDLC = SteamStore.selectedDepots(options[0].depots, includeDLC: true, additional: [additional, additional])
        precondition(withDLC.map(\.id) == [1, 3, 4, 5])
        try SteamStore.validateDepotAccess(base, includeDLC: false)
        try SteamStore.validateDepotAccess(withDLC, includeDLC: true)
        do {
            try SteamStore.validateDepotAccess(base, includeDLC: true)
            preconditionFailure("Unowned or unavailable DLC must not become a base-only success")
        } catch let e as StoreError { precondition(e.message.contains("Phantom Liberty")) }
        do {
            try SteamStore.validateDepotAccess([additional], includeDLC: true)
            preconditionFailure("DLC alone cannot satisfy base ownership")
        } catch let e as StoreError { precondition(e.message.contains("Cyberpunk 2077")) }
        precondition(SteamStore.selectedDepots(options[1].depots, includeDLC: false).map(\.gid) == [102, 107])
        precondition(SteamStore.resumeVersion(build: options[0], scope: .data, available: base) !=
                     SteamStore.resumeVersion(build: options[0], scope: .data, available: withDLC))
        precondition(SteamStore.resumeVersion(build: options[0], scope: .data, available: base) !=
                     SteamStore.resumeVersion(build: options[0], scope: .program, available: base))
        precondition(SteamStore.resumeVersion(build: options[0], scope: .data, available: base) !=
                     SteamStore.resumeVersion(build: options[1], scope: .data, available: options[1].depots))
        let overflow = KV.parse("""
        "branches" { "public" { "buildid" "200" } }
        "1" { "config" { "oslist" "macos" } "manifests" { "public" { "gid" "101" "download" "9223372036854775807" } } }
        "2" { "config" { "oslist" "macos" } "manifests" { "public" { "gid" "102" "download" "1" } } }
        """)
        let overflowingBuild = try SteamStore.macBuilds(in: overflow)[0]
        precondition(overflowingBuild.baseDownloadBytes == nil)
        precondition(options[1].detail == "Earlier version")
        precondition((try? SteamStore.macBuilds(in: KV())) == nil)
    }

    static func main() async throws {
        try checkSteamBuilds()
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        try checkResumeScope(tmp.appendingPathComponent("scope"))
        try await checkUpdate(tmp)
        try checkHostSelection()
        checkAdaptiveWindow()
        try await checkOrderedPrefetch(tmp.appendingPathComponent("prefetch"))
        try await checkRefillPause(tmp.appendingPathComponent("refillPause"))
        try await checkManyFiles(tmp.appendingPathComponent("manyFiles"))
        try await checkNotificationLoss(tmp.appendingPathComponent("notificationLoss"))
        try await checkLostNotificationPause(tmp.appendingPathComponent("lostPause"))
        try await checkFetchErrorAndResume(tmp.appendingPathComponent("fetchError"))
        try await checkPause(tmp.appendingPathComponent("download"))
        print("Store download tests passed")
    }

    static func checkResumeScope(_ root: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = DLFile(path: "fixture", size: 2, parts: [DLPart(chunk: 0, offset: 0, length: 2)])
        try Data([1, 2]).write(to: root.appendingPathComponent(file.path))
        let base = DLPlan(files: [file], chunkCount: 1, version: "steam-fixture-base", versionName: "fixture") { _ in Data([1, 2]) }
        var expansion = base; expansion.version = "steam-fixture-dlc"
        let journal = root.appendingPathComponent(".cyport-download.json")
        try JSONSerialization.data(withJSONObject: ["version": base.version, "files": ["fixture": 2]]).write(to: journal)
        let matching = Downloader(plan: base, dest: root)
        precondition(matching.matchingJournal && matching.remainingBytes() == 0)
        let different = Downloader(plan: expansion, dest: root)
        precondition(!different.matchingJournal && different.remainingBytes() == 2)
        let retained = try Data(contentsOf: root.appendingPathComponent(file.path))
        precondition(retained == Data([1, 2]))
    }

    static func checkUpdate(_ root: URL) async throws {
        let previous = UserDefaults.standard.object(forKey: "CyPortGameVersion")
        defer {
            UserDefaults.standard.set(previous, forKey: "CyPortGameVersion")
            GameData.reset()
        }
        let path = "archive/Mac/base.archive", voice = "archive/Mac/voice.archive"
        let data = Data([1, 2, 3])
        let entry: [String: Any] = ["size": data.count, "chunks": [[data.count, Hash.md5(data).hex]], "group": "base"]
        let ep1path = "archive/Mac/ep1/expansion.archive"
        let manifest: [String: Any] = [
            "version": "2.51",
            "files": [path: entry, voice: entry.merging(["group": "en"]) { _, new in new }, ep1path: entry.merging(["group": "ep1"]) { _, new in new }],
        ]
        let manifestDir = root.appendingPathComponent("manifest")
        try FileManager.default.createDirectory(at: manifestDir, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestDir.appendingPathComponent("CyPortData.json"))
        GameData.select(.init(name: "2.51", dir: manifestDir, number: 2.51))

        func expectUnavailable() async throws {
            do {
                _ = try await GameData.needed(root, offered: [], progress: { _ in })
                preconditionFailure("Expected missing required file to block the update")
            } catch let error as StoreError {
                precondition(error.message.contains(path))
            }
        }
        try await expectUnavailable()
        let local = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2, 4]).write(to: local)
        try await expectUnavailable() // same size, wrong contents
        let repair = try await GameData.needed(root, offered: [DLFile(path: path, size: 3, parts: [])], progress: { _ in })
        precondition(repair == [path])
        try data.write(to: local)
        try Data([1]).write(to: root.appendingPathComponent(voice)) // unavailable optional language
        let current = try await GameData.needed(root, offered: [], progress: { _ in })
        precondition(current.isEmpty)
        precondition(!SteamStore.hasExpansionFiles(root))
        let ep1url = root.appendingPathComponent(ep1path)
        try FileManager.default.createDirectory(at: ep1url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([9]).write(to: ep1url)
        precondition(SteamStore.hasExpansionFiles(root))
        do {
            _ = try await GameData.needed(root, offered: [], progress: { _ in })
            preconditionFailure("Installed expansion cannot be silently ignored")
        } catch let e as StoreError { precondition(e.message.contains(ep1path)) }
        let expansionRepair = try await GameData.needed(root, offered: [DLFile(path: ep1path, size: 3, parts: [])], progress: { _ in })
        precondition(expansionRepair == [ep1path])
        let oldDLC = try Data(contentsOf: ep1url)
        precondition(oldDLC == Data([9]))
    }

    static func checkHostSelection() throws {
        let pool = HostPool(["fast", "slow"])
        // Train both hosts equally: issue a burst before any completion, then report deterministic
        // latency samples. A known slow host must not accumulate a second speculative request.
        let samples = (0..<12).map { _ in pool.take() }
        precondition(samples.filter { $0 == "slow" }.count >= 3)
        precondition(samples.filter { $0 == "fast" }.count >= 3)
        for host in samples { pool.done(host, bytes: 1_000_000, seconds: host == "fast" ? 2 : 12) }
        let work = (0..<32).map { _ in pool.take() }
        precondition(work.filter { $0 == "slow" }.count <= 1)
        precondition(work.contains("slow"), "Keep a recovery probe")
        for host in work { pool.release(host) }
        let single = HostPool(["only"])
        for _ in 0..<4 { precondition(single.take() == "only"); single.done("only", bytes: 1, seconds: 12) }
        precondition(single.take() == "only" && single.take() == "only", "No alternative: use the lone server")
        single.release("only"); single.release("only")
        print("Host preference: at most one slow probe; lone host retained")
    }

    static func checkAdaptiveWindow() {
        var tuner = AdaptiveDownloadWindow()
        var n = 24
        for _ in 0..<4 { n = tuner.observe(rate: 10_000_000, current: n, min: 8, max: 64) }
        precondition(n == 28, "Probe by four requests after stable observations")
        for _ in 0..<2 { n = tuner.observe(rate: 10_000_000, current: n, min: 8, max: 64) }
        precondition(n == 24, "Flat throughput is not a benefit")
        for _ in 0..<2 { n = tuner.observe(rate: 10_000_000, current: n, min: 8, max: 64) }
        precondition(n == 24, "No immediate oscillation")
        tuner.reset()
        var bounded = 64
        for _ in 0..<10 { bounded = tuner.observe(rate: 10_000_000, current: bounded, min: 8, max: 64); precondition((8...64).contains(bounded)) }
    }

    private static func fixturePlan(_ chunks: [Int], probe: OrderedFetchProbe) -> DLPlan {
        DLPlan(files: [DLFile(path: "fixture", size: Int64(chunks.count),
                             parts: chunks.map { DLPart(chunk: $0, offset: 0, length: 1) })],
               chunkCount: (chunks.max() ?? 0) + 1, version: "ordered", versionName: "ordered") { try await probe.fetch($0) }
    }

    static func checkOrderedPrefetch(_ root: URL) async throws {
        let probe = OrderedFetchProbe()
        let sequence = [0, 1, 2, 2, 3, 4, 5]
        let downloader = Downloader(plan: fixturePlan(sequence, probe: probe), dest: root)
        downloader.parallel = 2
        downloader.aheadLimit = 5
        let running = Task { try await downloader.run(progress: { _ in }) }
        defer { running.cancel() }
        for _ in 0..<250 {
            if await probe.started.count >= 4 { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let held = await probe.started
        precondition(Set(held) == [0, 1, 2, 3] && held.count == 4, "Refill behind blocked head, respecting ahead budget and fetching shared chunk once")
        let peak = await probe.peak
        precondition(peak <= 2)
        // Wait briefly while the gate remains closed: no requests beyond the byte window.
        try await Task.sleep(nanoseconds: 20_000_000)
        let stillHeld = await probe.started
        precondition(stillHeld == held)
        await probe.releaseHead()
        try await running.value
        let output = try Data(contentsOf: root.appendingPathComponent("fixture"))
        precondition(output == Data(sequence.map(UInt8.init)), "Writes remain byte-for-byte ordered")
        let requests = await probe.started
        precondition(requests.count == 6 && Set(requests).count == 6, "Shared chunks are not duplicated")
        print("Ordered prefetch: 4 useful requests admitted behind a blocked head with 2 active slots")
    }

    static func checkRefillPause(_ root: URL) async throws {
        let probe = OrderedFetchProbe(blocked: [0, 3])
        let downloader = Downloader(plan: fixturePlan([0, 1, 2, 3, 4], probe: probe), dest: root)
        downloader.parallel = 2; downloader.aheadLimit = 4
        let running = Task { try await downloader.run(progress: { _ in }) }
        defer { running.cancel() }
        for _ in 0..<250 {
            if await probe.started.contains(3) { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let started = await probe.started
        precondition(started.contains(3))
        running.cancel()
        do { try await running.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError {}
        let cancelled = await probe.cancelled
        precondition(cancelled == [0, 3], "Pause cancels head and newly refilled request")
        var plan = downloader.plan
        plan.fetch = { Data([UInt8($0)]) }
        try await Downloader(plan: plan, dest: root).run(progress: { _ in })
        let output = try Data(contentsOf: root.appendingPathComponent("fixture"))
        precondition(output == Data([0, 1, 2, 3, 4]))
    }

    // Model the program-only path: small/empty files, shared chunks, rapid notifications,
    // a window that repeatedly drains to zero, and different request/byte limits.
    static func checkManyFiles(_ root: URL) async throws {
        for run in 0..<24 {
            let dir = root.appendingPathComponent("\(run)")
            var files: [DLFile] = [], expected: [Data] = []
            for i in 0..<12 {
                let count = (i + run) % 5
                let chunks = (0..<count).map { (i * 7 + $0 * 3 + run) % 19 }
                files.append(DLFile(path: "nested/file-\(i)", size: Int64(count * 2),
                                    parts: chunks.map { DLPart(chunk: $0, offset: 0, length: 2) }))
                expected.append(Data(chunks.flatMap { [UInt8($0), UInt8($0)] }))
            }
            let plan = DLPlan(files: files, chunkCount: 19, version: "fixture", versionName: "fixture") { i in
                if (i + run) % 3 == 0 { await Task.yield() }
                return Data([UInt8(i), UInt8(i)])
            }
            let download = Downloader(plan: plan, dest: dir)
            download.parallel = 1 + run % 4; download.aheadLimit = 1 + run % 11
            try await download.run(progress: { _ in })
            for (i, file) in files.enumerated() {
                let got = try Data(contentsOf: dir.appendingPathComponent(file.path))
                precondition(got == expected[i], "Ordered multi-file bytes must match")
            }
        }
        print("24 rapid 12-file plans passed, including empty files and drained windows")
    }

    static func checkNotificationLoss(_ root: URL) async throws {
        let probe = OrderedFetchProbe(blocked: [])
        let sequence = [0, 1, 1, 2, 3, 4, 0, 5]
        let downloader = Downloader(plan: fixturePlan(sequence, probe: probe), dest: root, makeCompletionChannel: {
            let channel = DownloadCompletionChannel(); channel.notifier.finish(); return channel
        })
        downloader.parallel = 2; downloader.aheadLimit = 4
        try await downloader.run(progress: { _ in })
        let got = try Data(contentsOf: root.appendingPathComponent("fixture"))
        precondition(got == Data(sequence.map(UInt8.init)))
        let requested = await probe.started
        precondition(requested.count == 6 && Set(requested).count == 6, "Recover known results instead of duplicating fetches")
        print("Forced notification termination recovered exactly once per unique chunk")
    }

    static func checkLostNotificationPause(_ root: URL) async throws {
        let probe = OrderedFetchProbe(blocked: [0, 1])
        let downloader = Downloader(plan: fixturePlan([0, 1, 2], probe: probe), dest: root, makeCompletionChannel: {
            let channel = DownloadCompletionChannel(); channel.notifier.finish(); return channel
        })
        downloader.parallel = 2; downloader.aheadLimit = 3
        let running = Task { try await downloader.run(progress: { _ in }) }
        defer { running.cancel() }
        for _ in 0..<250 {
            if await probe.started.count == 2 { break }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let started = await probe.started
        precondition(Set(started) == [0, 1])
        running.cancel()
        do { try await running.value; preconditionFailure("Expected cancellation") }
        catch is CancellationError {}
        let cancelled = await probe.cancelled
        precondition(cancelled == [0, 1], "Cancel both handles in fallback path")
    }

    static func checkFetchErrorAndResume(_ root: URL) async throws {
        let files = [
            DLFile(path: "first", size: 1, parts: [DLPart(chunk: 0, offset: 0, length: 1)]),
            DLFile(path: "second", size: 1, parts: [DLPart(chunk: 1, offset: 0, length: 1)])
        ]
        var plan = DLPlan(files: files, chunkCount: 2, version: "resume-real-error", versionName: "fixture") { i in
            if i == 1 { throw StoreError("expected synthetic fetch failure") }
            return Data([UInt8(i)])
        }
        do {
            try await Downloader(plan: plan, dest: root).run(progress: { _ in })
            preconditionFailure("Expected genuine fetch error")
        } catch let e as StoreError { precondition(e.message == "expected synthetic fetch failure") }
        let first = try Data(contentsOf: root.appendingPathComponent("first"))
        precondition(first == Data([0]))
        precondition(Downloader(plan: plan, dest: root).remainingBytes() == 1, "Completed file is journaled")
        plan.fetch = { i in
            precondition(i == 1, "Do not refetch journaled file")
            return Data([UInt8(i)])
        }
        try await Downloader(plan: plan, dest: root).run(progress: { _ in })
        let second = try Data(contentsOf: root.appendingPathComponent("second"))
        precondition(second == Data([1]))
    }

    static func checkPause(_ root: URL) async throws {
        let files = [DLFile(path: "fixture", size: 2, parts: [
            DLPart(chunk: 0, offset: 0, length: 1), DLPart(chunk: 1, offset: 0, length: 1),
        ])]
        let probe = FetchProbe()
        let plan = DLPlan(files: files, chunkCount: 2, version: "fixture", versionName: "fixture") { try await probe.fetch($0) }
        let download = Downloader(plan: plan, dest: root)
        let running = Task { try await download.run(progress: { _ in }) }
        for _ in 0..<100 {
            if await probe.started.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let started = await probe.started
        precondition(started == [0, 1], "Both chunk requests must be active before Pause")
        running.cancel()
        do {
            try await running.value
            preconditionFailure("Expected Pause to cancel the download")
        } catch is CancellationError {}
        for _ in 0..<100 {
            if await probe.cancelled.count == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let cancelled = await probe.cancelled
        precondition(cancelled == [0, 1], "Pause must cancel both active and prefetched chunks")
        var resume = plan
        resume.fetch = { Data([UInt8($0)]) }
        try await Downloader(plan: resume, dest: root).run(progress: { _ in })
        let output = try Data(contentsOf: root.appendingPathComponent("fixture"))
        precondition(output == Data([0, 1]))
    }
}
