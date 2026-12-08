import Foundation
import XCTest
@testable import MacEverythingApp

final class AITopicRemovalTests: XCTestCase {
    func testExistingHarnessCacheSurvivesReaderAndWriterReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("maceverything-topic-removal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("index.sqlite")
        do { _ = try AITopicIndex(url: url) }

        do {
            let seed = try AITopicSQL(url)
            try seed.run("""
                INSERT INTO topics(id,session,provider,title,project,modified,desktop,transcript,archived,excerpt)
                VALUES('harness:legacy','legacy','harness','legacy harness topic','',1,'','',0,'');
                INSERT INTO topic_docs(topic,folded,bytes,boundaries)
                SELECT pk,X'00',1,X'' FROM topics WHERE provider='harness';
                """)
        }

        let legacy = try AITopicIndex(url: url, readOnly: true)
        XCTAssertEqual(try legacy.count(), 1)
        XCTAssertEqual(try legacy.search("").topics.map(\.provider), [.harness])
        XCTAssertEqual(try legacy.topic("harness:legacy")?.title, "legacy harness topic")
        let beforeCleanup = try AITopicSQL(url, readOnly: true)
        let staleRows = try beforeCleanup.prepare("SELECT count(*) FROM topics WHERE provider='harness'")
        _ = try staleRows.next()
        XCTAssertEqual(staleRows.int(0), 1)

        let reopened = try AITopicIndex(url: url)
        XCTAssertEqual(try reopened.count(), 1)
        XCTAssertEqual(try reopened.topic("harness:legacy")?.provider, .harness)
        let remainingRows = try reopened.sql.prepare("SELECT count(*) FROM topics WHERE provider='harness'")
        _ = try remainingRows.next()
        XCTAssertEqual(remainingRows.int(0), 1)

        let suite = "maceverything-topic-removal-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "aiTopicsProvider.harness.enabled")
        let manager = AITopicManager(defaults: defaults, detectProviders: { [] })
        XCTAssertEqual(manager.enabledProviders, [.harness])
    }
}
