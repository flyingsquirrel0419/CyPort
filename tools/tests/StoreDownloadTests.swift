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
