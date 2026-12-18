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

extension CodexCompressedRolloutTests {
    func testReviewBadFileAndDeletedConversation() throws {
        try requireDecoder()
        let bad = sessions.appendingPathComponent("bad.jsonl.zst"), good = sessions.appendingPathComponent("good.jsonl")
        try body("good","deleted phrase").write(to: good)
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        try FileManager.default.removeItem(at: good)
        try Data([0x28, 0xb5, 0x2f, 0xfd, 0x00, 0x01, 0x02]).write(to: bad)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("deleted phrase").topics.map(\.id), [])
    }
    func testReviewMetadataBlank() throws {
        try requireDecoder()
        let file = sessions.appendingPathComponent("display.jsonl.zst")
        try frame(body("display","fallback title")).write(to: file)
        let state = try AITopicSQL(codex.appendingPathComponent("state_1.sqlite"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT)")
        let row = try state.prepare("INSERT INTO threads VALUES(?,?,?)")
        row.bind(["display","",file.path]); _ = try row.next()
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:display")?.title, "fallback title")
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:display")?.title, "fallback title")
    }
}

extension CodexCompressedRolloutTests {
    func testFailedFilePreservesOnlyItsCommittedOwnerAcrossRestartAndRecovery() throws {
        try requireDecoder()
        let kept = sessions.appendingPathComponent("kept.jsonl.zst")
        let removed = sessions.appendingPathComponent("removed.jsonl.zst")
        try frame(body("kept","last committed text")).write(to: kept)
        try frame(body("removed","stale deleted text")).write(to: removed)
        let index = try AITopicIndex(url: db)
        try importer(index).refresh(providers: [.codex])
        try FileManager.default.removeItem(at: removed)

        // Valid new header, but a bad tail: neither the provisional owner nor its messages survive.
        try (frame(body("provisional","broken new text")) + Data([1,2,3])).write(to: kept)
        try importer(index).refresh(providers: [.codex])
        XCTAssertEqual(try index.search("last committed text").topics.map(\.id), ["kept"])
        XCTAssertTrue(try index.search("stale deleted text").topics.isEmpty)
        XCTAssertNil(try index.topic("codex:provisional"))

        // No readable header at all following another restart; an exact persisted owner still exists.
        try Data([0,1,2]).write(to: kept)
        try importer(index).refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:kept")?.title, "last committed text")
        try frame(body("newowner","repaired new text")).write(to: kept)
        try importer(index).refresh(providers: [.codex])
        XCTAssertNil(try index.topic("codex:kept"))
        XCTAssertEqual(try index.search("repaired new text").topics.map(\.id), ["newowner"])
    }

    func testDamagedRolloutDoesNotReviveDeletedStateBackedSession() throws {
        try requireDecoder()
        let log = sessions.appendingPathComponent("deleted.jsonl.zst")
        try frame(body("authoritative","body of deleted thread")).write(to: log)
        let state = try AITopicSQL(codex.appendingPathComponent("state_1.sqlite"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT)")
        let row = try state.prepare("INSERT INTO threads VALUES(?,?,?)")
        row.bind(["authoritative", "Before deletion", log.path]); _ = try row.next()
        let index = try AITopicIndex(url: db)
        try importer(index).refresh(providers: [.codex])
        try state.run("DELETE FROM threads")
        try Data([0,1,2]).write(to: log)
        try importer(index).refresh(providers: [.codex])
        XCTAssertNil(try index.topic("codex:authoritative"))
    }

    func testWarmDisplayUsesTranscriptNotStaleMetadataWithoutDecoderAcrossRestart() throws {
        try requireDecoder()
        let plain = sessions.appendingPathComponent("labels.jsonl")
        let log = plain.appendingPathExtension("zst")
        try frame(body("labels","real transcript label")).write(to: log)
        let state = try AITopicSQL(codex.appendingPathComponent("state_1.sqlite"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT,first_user_message TEXT)")
        let row = try state.prepare("INSERT INTO threads VALUES(?,?,?,?)")
        row.bind(["labels","Manual name",plain.path,"Manual excerpt"]); _ = try row.next()
        let index = try AITopicIndex(url: db)
        try importer(index).refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:labels")?.title, "Manual name")

        try state.run("UPDATE threads SET title='',first_user_message=''")
        let restarted = importer(index)
        CodexZstdRollout.executableOverride = { nil }
        defer { CodexZstdRollout.executableOverride = nil }
        try restarted.refreshMetadata(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:labels")?.title, "real transcript label")
        XCTAssertEqual(try index.topic("codex:labels")?.excerpt, "real transcript label")
        try restarted.refresh(providers: [.codex], metadataAlreadyRefreshed: true)
        XCTAssertEqual(try index.topic("codex:labels")?.title, "real transcript label")
        XCTAssertEqual(restarted.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)

        try state.run("UPDATE threads SET title='New explicit title'")
        try restarted.refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:labels")?.title, "New explicit title")
        XCTAssertEqual(try index.topic("codex:labels")?.excerpt, "real transcript label")
        XCTAssertEqual(restarted.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)

        CodexZstdRollout.executableOverride = nil
        try frame(body("labels","new grounded excerpt")).write(to: log)
        try restarted.refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:labels")?.title, "New explicit title")
        XCTAssertEqual(try index.topic("codex:labels")?.excerpt, "new grounded excerpt")
        XCTAssertEqual(restarted.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
    }
}

extension CodexCompressedRolloutTests {
    func testLegacyCursorKeepsLastKnownLabelUntilOneTimeBackfill() throws {
        try requireDecoder()
        let log = sessions.appendingPathComponent("legacy.jsonl.zst")
        try frame(body("legacy","legacy fallback")).write(to: log)
        let state = try AITopicSQL(codex.appendingPathComponent("state_1.sqlite"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT)")
        let row = try state.prepare("INSERT INTO threads VALUES(?,?,?)")
        row.bind(["legacy","",log.path]); _ = try row.next()
        let index = try AITopicIndex(url: db)
        try importer(index).refresh(providers: [.codex])
        // Previous app versions committed cursors and topic rows but not derived-display records.
        try AITopicSQL(db).run("DELETE FROM codex_rollout_display")
        CodexZstdRollout.executableOverride = { nil }
        defer { CodexZstdRollout.executableOverride = nil }
        let upgraded = importer(index)
        try upgraded.refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:legacy")?.title, "legacy fallback")
        XCTAssertEqual(try index.topic("codex:legacy")?.excerpt, "legacy fallback")

        CodexZstdRollout.executableOverride = nil
        try upgraded.refresh(providers: [.codex])
        XCTAssertEqual(upgraded.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
        try upgraded.refresh(providers: [.codex])
        XCTAssertEqual(upgraded.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
        XCTAssertEqual(try index.topic("codex:legacy")?.title, "legacy fallback")
    }
}

extension CodexCompressedRolloutTests {
    func testUnchangedRejectedFrameBacksOffWithoutDelayingRepairOrOtherRefreshes() throws {
        try requireDecoder()
        let broken = sessions.appendingPathComponent("bad.jsonl.zst")
        let ordinary = sessions.appendingPathComponent("ordinary.jsonl")
        try Data([0,1,2]).write(to: broken)
        try body("live","deletable peer").write(to: ordinary)
        let index = try AITopicIndex(url: db), reader = importer(index)
        var now: TimeInterval = 100
        reader.codexRetryTime = { now }
        for _ in 0..<2 {
            try reader.refresh(providers: [.codex])
            XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
        }
        try FileManager.default.removeItem(at: ordinary)
        for _ in 0..<8 {
            try reader.refresh(providers: [.codex])
            XCTAssertEqual(reader.lastCodexDiscoveryMetrics.unchangedInvalidFramesDeferred, 1)
            XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
            XCTAssertNil(try index.topic("codex:live"))
        }
        now += 60
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
        try frame(body("repaired","repaired during backoff")).write(to: broken)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 1)
        XCTAssertEqual(try index.search("repaired during backoff").topics.map(\.id), ["repaired"])
    }
}

extension CodexCompressedRolloutTests {
    func testPromotionToCanonicalSQLiteDropsObsoleteRolloutLabelsInSameRefresh() throws {
        try requireDecoder()
        let log = sessions.appendingPathComponent("promote.jsonl.zst")
        try frame(body("promote","retired-file-only label")).write(to: log)
        let state = try AITopicSQL(codex.appendingPathComponent("state_1.sqlite"))
        try state.run("CREATE TABLE threads(id TEXT PRIMARY KEY,title TEXT,rollout_path TEXT)")
        let row = try state.prepare("INSERT INTO threads VALUES(?,?,?)")
        row.bind(["promote","",log.path]); _ = try row.next()
        let index = try AITopicIndex(url: db), reader = importer(index)
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.topic("codex:promote")?.title, "retired-file-only label")

        let history = try AITopicSQL(codex.appendingPathComponent("thread_history_1.sqlite"))
        try history.run("CREATE TABLE thread_items(thread_id TEXT,item_id TEXT,item_type TEXT,item_json TEXT,rollout_ordinal INTEGER)")
        let message = try history.prepare("INSERT INTO thread_items VALUES(?,?,?,?,?)")
        message.bind(["promote","1","agentMessage",#"{"type":"agentMessage","text":"current canonical message"}"#,"1"])
        _ = try message.next()
        try reader.refresh(providers: [.codex])
        XCTAssertEqual(try index.search("current canonical message").topics.map(\.id), ["promote"])
        XCTAssertTrue(try index.search("retired-file-only label").topics.isEmpty)
        XCTAssertNotEqual(try index.topic("codex:promote")?.excerpt, "retired-file-only label")
        XCTAssertEqual(reader.lastCodexDiscoveryMetrics.compressedStreamsOpened, 0)
    }
}
