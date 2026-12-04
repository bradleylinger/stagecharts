import XCTest
import ChordProKit
@testable import PlanningCenterKit

/// Answers requests from canned JSON by path, and records what was sent.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var routes: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var sent: [(method: String, path: String, body: String)] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        var body = ""
        if let s = request.httpBodyStream {
            s.open(); var buf = [UInt8](repeating: 0, count: 65536); let n = s.read(&buf, maxLength: buf.count); s.close()
            body = String(decoding: buf[0..<max(n, 0)], as: UTF8.self)
        }
        Self.sent.append((request.httpMethod ?? "GET", url.path, body))
        let (code, json) = Self.routes[request.httpMethod! + " " + url.path] ?? (404, "{}")
        let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class PlanningCenterKitTests: XCTestCase {
    var client: PlanningCenterClient!

    override func setUp() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        client = PlanningCenterClient(session: URLSession(configuration: config), token: { "tok" })
        StubProtocol.routes = [:]
        StubProtocol.sent = []
    }

    let itemsJSON = """
    {"data":[
      {"type":"Item","id":"11","attributes":{"item_type":"header","title":"Worship","sequence":1}},
      {"type":"Item","id":"12","attributes":{"item_type":"song","title":"Amazing Grace","sequence":2,"key_name":"G"},
       "relationships":{"song":{"data":{"type":"Song","id":"s1"}},"arrangement":{"data":{"type":"Arrangement","id":"a1"}},
                        "key":{"data":{"type":"Key","id":"k1"}}}},
      {"type":"Item","id":"13","attributes":{"item_type":"item","title":"Announcements","sequence":3}},
      {"type":"Item","id":"14","attributes":{"item_type":"song","title":"Way Maker","sequence":4,"key_name":"Bb"},
       "relationships":{"song":{"data":{"type":"Song","id":"s2"}},"arrangement":{"data":null},"key":{"data":null}}}
    ],
    "included":[
      {"type":"Song","id":"s1","attributes":{"title":"Amazing Grace (My Chains Are Gone)","author":"Chris Tomlin","ccli_number":4768151,"copyright":"2006 sixsteps"}},
      {"type":"Arrangement","id":"a1","attributes":{"name":"Default","bpm":72.0,"meter":"3/4","chord_chart":"VERSE 1\\nG        C    G\\nAmazing grace how sweet","chord_chart_key":"G"}},
      {"type":"Key","id":"k1","attributes":{"name":"Default","starting_key":"A","starting_minor":false}},
      {"type":"Song","id":"s2","attributes":{"title":"Way Maker","ccli_number":null}}
    ],
    "links":{}}
    """

    func testItemsDecodeWithIncludes() async throws {
        StubProtocol.routes["GET /services/v2/service_types/1/plans/9/items"] = (200, itemsJSON)
        let items = try await client.items(serviceType: "1", plan: "9")
        XCTAssertEqual(items.map(\.id), ["11", "12", "13", "14"])
        let grace = items[1]
        XCTAssertTrue(grace.isSong)
        XCTAssertEqual(grace.song?.ccli, "4768151")
        XCTAssertEqual(grace.arrangement?.bpm, 72)
        XCTAssertEqual(grace.arrangement?.chordChartKey, "G")
        XCTAssertEqual(grace.plannedKey, Key("A"), "the chosen arrangement key wins over key_name")
        XCTAssertEqual(items[3].plannedKey, Key("Bb"))
        XCTAssertNil(items[3].song?.ccli)
        XCTAssertEqual(StubProtocol.sent.first?.path, "/services/v2/service_types/1/plans/9/items")
    }

    func testPagingFollowsNextLinks() async throws {
        StubProtocol.routes["GET /services/v2/service_types"] = (200, """
        {"data":[{"type":"ServiceType","id":"1","attributes":{"name":"Sunday"}}],
         "links":{"next":"https://api.planningcenteronline.com/services/v2/service_types2"}}
        """)
        StubProtocol.routes["GET /services/v2/service_types2"] = (200, """
        {"data":[{"type":"ServiceType","id":"2","attributes":{"name":"Youth"}}],"links":{}}
        """)
        let types = try await client.serviceTypes()
        XCTAssertEqual(types.map(\.name), ["Sunday", "Youth"])
    }

    func testPlansAndErrors() async throws {
        StubProtocol.routes["GET /services/v2/service_types/1/plans"] = (200, """
        {"data":[{"type":"Plan","id":"9","attributes":{"title":null,"series_title":"Advent","dates":"December 7, 2026",
          "sort_date":"2026-12-07T10:00:00Z","items_count":8}}]}
        """)
        let plans = try await client.plans(serviceType: "1")
        XCTAssertEqual(plans.first?.displayTitle, "Advent")
        XCTAssertNotNil(plans.first?.sortDate)
        XCTAssertEqual(plans.first?.itemsCount, 8)

        StubProtocol.routes["GET /services/v2"] = (401, "{}")
        do { _ = try await client.organizationName(); XCTFail() } catch { XCTAssertEqual(error as? PCOError, .notSignedIn) }
    }

    func testSendingKeyAndOrder() async throws {
        StubProtocol.routes["PATCH /services/v2/service_types/1/plans/9/items/12"] = (200, "{}")
        StubProtocol.routes["POST /services/v2/service_types/1/plans/9/item_reorder"] = (204, "")
        try await client.setItemKey(serviceType: "1", plan: "9", item: "12", keyID: "k7")
        try await client.reorder(serviceType: "1", plan: "9", itemIDs: ["11", "14", "13", "12"])
        XCTAssertEqual(StubProtocol.sent.map(\.method), ["PATCH", "POST"])
        XCTAssertTrue(StubProtocol.sent[0].body.contains("\"key_id\":\"k7\""))
        XCTAssertTrue(StubProtocol.sent[1].body.contains("PlanItemReorder"))
        XCTAssertTrue(StubProtocol.sent[1].body.contains("[\"11\",\"14\",\"13\",\"12\"]"))
    }

    func testReorderKeepsNonSongItemsInPlace() {
        func item(_ id: String, _ song: Bool) -> PCOItem {
            PCOItem(id: id, itemType: song ? "song" : "header", title: id, sequence: 0)
        }
        let items = [item("h", false), item("a", true), item("x", false), item("b", true), item("c", true)]
        XCTAssertEqual(PlanningCenterMatch.reorderedItems(items, songOrder: ["c", "a", "b"]), ["h", "c", "x", "a", "b"])
        XCTAssertNil(PlanningCenterMatch.reorderedItems(items, songOrder: ["a", "b", "c"]))
        // Songs removed locally keep their place at the end of the song slots.
        XCTAssertEqual(PlanningCenterMatch.reorderedItems(items, songOrder: ["b", "a"]), ["h", "b", "x", "a", "c"])
    }

    func testKeyMatchingAndTitles() {
        let keys = [PCOKey(id: "1", name: "Orig", startingKey: "G", startingMinor: false),
                    PCOKey(id: "2", name: "Low", startingKey: "E", startingMinor: true)]
        XCTAssertEqual(PlanningCenterMatch.keyID(for: Key("G")!, in: keys), "1")
        XCTAssertEqual(PlanningCenterMatch.keyID(for: Key("Em")!, in: keys), "2")
        XCTAssertNil(PlanningCenterMatch.keyID(for: Key("A")!, in: keys))
        XCTAssertEqual(PlanningCenterMatch.normalizedTitle("Amazing Grace (My Chains Are Gone)"), "amazing grace")
        XCTAssertEqual(PlanningCenterMatch.normalizedTitle("The Blessing [Live]"), "blessing")
        XCTAssertEqual(PlanningCenterMatch.normalizedTitle("Holy, Holy, Holy!"), "holy holy holy")
    }

    func testChordChartConversion() {
        let chart = """
        VERSE 1
        G        C        G
        Amazing grace how sweet the sound
            D
        That saved a wretch

        [Chorus]
        C   G   D   Em
        Oh [G]my God
        PAGE_BREAK
        BRIDGE:
        Em  C  G  D (x2)
        """
        let out = PlainChordSheet.chordPro(chart, info: .init(title: "Grace", key: Key("G"), tempo: 72, ccli: "123",
                                                              source: "planning-center"))
        XCTAssertTrue(out.contains("{title: Grace}"))
        XCTAssertTrue(out.contains("{key: G}"))
        XCTAssertTrue(out.contains("{comment: Verse 1}"))
        XCTAssertTrue(out.contains("[G]Amazing g[C]race how [G]sweet the sound"), out)
        XCTAssertTrue(out.contains("That[D] saved a wretch"), out)
        XCTAssertTrue(out.contains("{comment: Chorus}"))
        XCTAssertTrue(out.contains("[C] [G] [D] [Em]"), out)
        XCTAssertTrue(out.contains("Oh [G]my God"))
        XCTAssertFalse(out.contains("PAGE_BREAK"))
        XCTAssertTrue(out.contains("{comment: Bridge}"))
        XCTAssertTrue(out.contains("[(x2)]"), out)
        let song = ChordProSong(out)
        XCTAssertEqual(song.source, .convertedPDF)
        XCTAssertEqual(song.sections.map(\.label), ["Verse 1", "Chorus", "Bridge"])
        XCTAssertEqual(song.ccli, "123")
    }
}
