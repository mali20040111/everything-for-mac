import Foundation
import XCTest
@testable import MacEverythingApp

final class CodexCompressedRolloutTests: XCTestCase {
    private var root: URL!
    private var home: URL { root.appendingPathComponent("home") }
    private var codex: URL { home.appendingPathComponent(".codex") }
    private var sessions: URL { codex.appendingPathComponent("sessions/2026/12/18") }
    private var archive: URL { codex.appendingPathComponent("archived_sessions") }
    private var db: URL { root.appendingPathComponent("isolated.sqlite") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("oilfind-zstd-" + UUID().uuidString)
        for dir in [sessions, archive] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func body(_ id: String, _ phrase: String) throws -> Data {
        let meta: [String: Any] = ["type":"session_meta", "payload":["id":id,"cwd":"/synthetic"]]
        let msg: [String: Any] = ["type":"response_item", "payload":["type":"message","role":"user","content":[["type":"input_text","text":phrase]]]]
        return try JSONSerialization.data(withJSONObject: meta) + Data([10]) + JSONSerialization.data(withJSONObject: msg) + Data([10])
    }

    // A standard single-segment Zstandard frame containing raw blocks. No compression library is needed to create fixtures.
    private func frame(_ payload: Data) -> Data {
        var data = Data([0x28,0xb5,0x2f,0xfd,0xa0])
        var length = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        var offset = 0
        repeat {
            let count = min(128 * 1024, payload.count - offset)
            let block = (count << 3) | (offset + count == payload.count ? 1 : 0)
            data.append(contentsOf: [UInt8(truncatingIfNeeded: block), UInt8(truncatingIfNeeded: block >> 8), UInt8(truncatingIfNeeded: block >> 16)])
            data.append(payload[offset..<(offset + count)]); offset += count
        } while offset < payload.count
        return data
    }

    private func importer(_ index: AITopicIndex) -> AITopicIndexer {
        AITopicIndexer(index: index, locations: .init(home: home, codex: codex))
    }

    private func requireDecoder() throws { try XCTSkipUnless(CodexZstdRollout.executable != nil, "No optional local zstd decoder") }

    func testCompressedPlainSiblingArchiveAndRestart() throws {
        try requireDecoder()
        let compressed = sessions.appendingPathComponent("only.jsonl.zst"), plain = sessions.appendingPathComponent("live.jsonl")
        let sibling = plain.appendingPathExtension("zst"), archived = archive.appendingPathComponent("old.jsonl.zst")
        try frame(body("cold","compressed only unique phrase")).write(to: compressed)
        try body("live","ordinary editable phrase").write(to: plain)
        try frame(body("live","outdated sibling phrase")).write(to: sibling)
        try frame(body("old","private archived phrase")).write(to: archived)
        // Even a newer compressed sibling must not supersede the editable plain rollout.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: sibling.path)
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 2)
        XCTAssertEqual(try index.search("compressed only unique phrase").topics.map(\.id), ["cold"])
        XCTAssertEqual(try index.search("ordinary editable phrase").topics.map(\.id), ["live"])
        XCTAssertTrue(try index.search("outdated sibling phrase").topics.isEmpty)
        XCTAssertTrue(try index.search("private archived phrase").topics.isEmpty)
        XCTAssertEqual(try index.topic("codex:old")?.archived, true)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.headerBytesRead, 0)
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
        let reopened = try AITopicIndex(url: db), restarted = importer(reopened)
        try restarted.refresh(providers: [.codex])
        XCTAssertEqual(try reopened.search("compressed only unique phrase").topics.map(\.id), ["cold"])
        XCTAssertEqual(restarted.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
        XCTAssertEqual(restarted.lastCodexDiscoveryMetrics.headersParsed, 1, "Only the plain file needs to re-read its header after restart")
    }

    func testCorruptRewriteRetainsPreviousResultAndSuccessfulRetryReplacesIt() throws {
        try requireDecoder()
        let log = sessions.appendingPathComponent("retry.jsonl.zst")
        try frame(body("retry","known good original")).write(to: log)
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        let replacement = try frame(body("retry","new distinct replacement"))
        try (replacement + Data([1,2,3,4,5])).write(to: log)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("known good original").topics.map(\.id), ["retry"])
        XCTAssertTrue(try index.search("new distinct replacement").topics.isEmpty)
        try replacement.write(to: log)
        try reader.refresh(providers: [.codex])
        XCTAssertTrue(try index.search("known good original").topics.isEmpty)
        XCTAssertEqual(try index.search("new distinct replacement").topics.map(\.id), ["retry"])
    }

    func testCanonicalHistoryWithStalePlainPathDoesNotOpenCompressedSibling() throws {
        let state = try AITopicSQL(codex.appendingPathComponent("state_5.sqlite"))
        let plain = sessions.appendingPathComponent("stored.jsonl")
        try frame(body("stateid","unused compressed historical content")).write(to: plain.appendingPathExtension("zst"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT)")
        let metadata = try state.prepare("INSERT INTO threads VALUES(?,?,?)")
        metadata.bind(["stateid","Example",plain.path]); _ = try metadata.next()
        let history = try AITopicSQL(codex.appendingPathComponent("thread_history_1.sqlite"))
        try history.run("CREATE TABLE thread_items(thread_id TEXT,item_id TEXT,item_type TEXT,item_json TEXT,rollout_ordinal INTEGER,updated_at_ordinal INTEGER,PRIMARY KEY(thread_id,item_id))")
        let row = try history.prepare("INSERT INTO thread_items VALUES(?,?,?,?,?,?)")
        row.bind(["stateid","one","agentMessage",#"{"type":"agentMessage","text":"official database content"}"#,"1","1"]); _ = try row.next()
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("official database content").topics.map(\.id), ["stateid"])
        XCTAssertTrue(try index.search("unused compressed historical content").topics.isEmpty)
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.canonicalHistoryPathsSkipped, 1)
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
    }

    func testMetadataOnlySourceKeepsItsTitleWithoutRedecodingOnRefresh() throws {
        try requireDecoder()
        let plain = root.appendingPathComponent("outside-enumerated-roots.jsonl")
        try frame(body("external","fallback from rotated external log")).write(to: plain.appendingPathExtension("zst"))
        let state = try AITopicSQL(codex.appendingPathComponent("state_1.sqlite"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT)")
        let row = try state.prepare("INSERT INTO threads VALUES(?,?,?)")
        row.bind(["external","Authoritative database title",plain.path]); _ = try row.next()
        let index = try AITopicIndex(url: db), first = importer(index)
        try first.refresh(providers: [.codex])
        XCTAssertEqual(first.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
        XCTAssertEqual(try index.search("rotated external log").topics.map(\.title), ["Authoritative database title"])
        let restarted = importer(index)
        try restarted.refresh(providers: [.codex])
        XCTAssertEqual(restarted.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
        XCTAssertEqual(try index.search("rotated external log").topics.count, 1)
    }

    func testLargeIgnoredRecordDoesNotSwallowFollowingMessage() throws {
        try requireDecoder()
        let file = sessions.appendingPathComponent("large.jsonl.zst")
        let first = try body("large","before embedded asset")
        var bytes = first + Data(#"{"type":"attachment","data":""#.utf8)
        bytes.append(Data(repeating: 97, count: 9 * 1024 * 1024))
        bytes.append(contentsOf: [34, 125, 10])
        var last = try body("large","message after enormous asset")
        last = last.suffix(from: try XCTUnwrap(last.firstIndex(of: 10)) + 1)
        bytes.append(last.dropLast())  // Final valid JSON record without trailing newline.
        try frame(bytes).write(to: file)
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("before embedded asset").topics.map(\.id), ["large"])
        XCTAssertEqual(try index.search("message after enormous asset").topics.map(\.id), ["large"])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
    }

    func testMissingDecoderDoesNotBlockOrdinaryReconciliation() throws {
        let compressed = sessions.appendingPathComponent("cold.jsonl.zst")
        let plain = sessions.appendingPathComponent("live.jsonl")
        try frame(body("cold", "unreadable without zstd")).write(to: compressed)
        try body("live", "ordinary deletable phrase").write(to: plain)
        CodexZstdRollout.executableOverride = { nil }
        defer { CodexZstdRollout.executableOverride = nil }

        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("ordinary deletable phrase").topics.map(\.id), ["live"])

        try FileManager.default.removeItem(at: plain)
        try reader.refresh(providers: [.codex])
        XCTAssertTrue(try index.search("ordinary deletable phrase").topics.isEmpty)
    }

    func testCorruptFrameDoesNotForceHealthyCompressedSiblingToRedecode() throws {
        try requireDecoder()
        let good = sessions.appendingPathComponent("good.jsonl.zst")
        let bad = sessions.appendingPathComponent("bad.jsonl.zst")
        try frame(body("good", "healthy compressed phrase")).write(to: good)
        try Data([0x28, 0xb5, 0x2f, 0xfd, 0x00, 0x01, 0x02]).write(to: bad)
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("healthy compressed phrase").topics.map(\.id), ["good"])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 2)

        // Second in-memory refresh should only re-attempt the damaged frame, not re-decode the healthy one.
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
    }
}
