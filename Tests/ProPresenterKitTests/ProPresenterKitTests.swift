import XCTest
@testable import ProPresenterKit

final class WebSocketFrameTests: XCTestCase {
    /// RFC 6455's own example handshake.
    func testAcceptKey() {
        XCTAssertEqual(WebSocketFrame.accept(for: "dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
    }

    func testRoundTripSizes() {
        for n in [0, 5, 125, 126, 300, 65_535, 70_000] {
            let payload = Data((0..<n).map { UInt8($0 % 256) })
            let frame = WebSocketFrame.encode(payload, opcode: .text, mask: [9, 8, 7, 6])
            let d = WebSocketFrame.decode(frame)
            XCTAssertEqual(d?.payload, payload, "\(n) bytes")
            XCTAssertEqual(d?.length, frame.count)
            XCTAssertEqual(d?.opcode, 1)
            XCTAssertEqual(d?.fin, true)
            XCTAssertNil(WebSocketFrame.decode(frame.prefix(frame.count - 1)), "incomplete frame waits")
        }
    }

    /// A server's (unmasked) frame, from RFC 6455 §5.7: "Hello".
    func testUnmaskedServerFrame() {
        let d = WebSocketFrame.decode(Data([0x81, 0x05, 0x48, 0x65, 0x6c, 0x6c, 0x6f]))
        XCTAssertEqual(d.map { String(data: $0.payload, encoding: .utf8) }, "Hello")
        // RFC 6455's masked "Hello".
        let m = WebSocketFrame.decode(Data([0x81, 0x85, 0x37, 0xfa, 0x21, 0x3d, 0x7f, 0x9f, 0x4d, 0x51, 0x58]))
        XCTAssertEqual(m.map { String(data: $0.payload, encoding: .utf8) }, "Hello")
    }
}

final class ProPresenterRemoteTests: XCTestCase {
    func testMessages() throws {
        func obj(_ s: String) throws -> [String: String] { try XCTUnwrap(JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: String]) }
        XCTAssertEqual(try obj(PPRemote.authenticate(protocol: 701, password: "pw\"x")),
                       ["action": "authenticate", "protocol": "701", "password": "pw\"x"])
        XCTAssertEqual(try PPRemote.messages(for: .next, pro7: true, looks: [], macros: []).map(obj), [["action": "presentationTriggerNext"]])
        XCTAssertEqual(try PPRemote.messages(for: .clear(.slide), pro7: false, looks: [], macros: []).map(obj), [["action": "clearText"]])
        XCTAssertEqual(try PPRemote.messages(for: .stageMessage("Band: 2 min"), pro7: false, looks: [], macros: []).map(obj),
                       [["action": "stageDisplaySendMessage", "stageDisplayMessage": "Band: 2 min"]])
        // Looks and macros: 7 only, and only ones ProPresenter has (by name, any case).
        let macros = [PPItem(id: "AB-12", name: "Walk-in")]
        XCTAssertEqual(try PPRemote.messages(for: .macro("walk-in"), pro7: true, looks: [], macros: macros).map(obj),
                       [["action": "macrosTrigger", "macroID": "AB-12"]])
        XCTAssertTrue(PPRemote.messages(for: .macro("walk-in"), pro7: false, looks: [], macros: macros).isEmpty)
        XCTAssertTrue(PPRemote.messages(for: .macro("Other"), pro7: true, looks: [], macros: macros).isEmpty)
        XCTAssertTrue(PPRemote.messages(for: .clear(.messages), pro7: false, looks: [], macros: []).isEmpty)
    }

    func testLeadingRequests() {
        XCTAssertEqual(PPAPI.show("U 1", slide: 3).path, "/v1/presentation/U%201/3/trigger")
        XCTAssertEqual(PPAPI.focus("U1").path, "/v1/presentation/U1/focus")
        XCTAssertEqual(PPAPI.libraryIDs(Data(#"[{"uuid":"804C","name":"Default","index":0}]"#.utf8)), ["804C"])
        XCTAssertEqual(PPAPI.libraryItems(Data(#"{"update_type":"all","items":[{"uuid":"F7D3","name":"adsf","index":0}]}"#.utf8)), [PPItem(id: "F7D3", name: "adsf")])
        XCTAssertEqual(PPAPI.playlistIDs(Data(#"[{"id":{"uuid":"F1","name":"Folder","index":0},"field_type":"group","children":[{"id":{"uuid":"P2","name":"Sunday","index":0},"field_type":"playlist","children":[]}]},{"id":{"uuid":"P1","name":"Playlist","index":1},"field_type":"playlist","children":[]}]"#.utf8)), ["P2", "P1"])
        XCTAssertEqual(PPAPI.playlistItems(Data(#"{"id":{"name":"Playlist","index":0,"uuid":"71B1"},"items":[{"id":{"name":"adsf","index":0,"uuid":"24E3"},"type":"presentation","is_hidden":false,"is_pco":false,"presentation_info":{"presentation_uuid":"F7D3"}},{"id":{"name":"Header","index":1,"uuid":"H"},"type":"header"}]}"#.utf8)), [PPItem(id: "F7D3", name: "adsf")])
        XCTAssertEqual(PPRemote.name(ofPath: "/Users/x/Documents/ProPresenter6/Way Maker.pro6"), "Way Maker")
        XCTAssertEqual(PPRemote.name(ofPath: #"C:\Users\x\Way Maker.pro"#), "Way Maker")
        XCTAssertEqual(PPRemote.parse(#"{"action":"libraryRequest","library":["/a/Way Maker.pro6","/a/Holy.pro6"]}"#), .library(["/a/Way Maker.pro6", "/a/Holy.pro6"]))
        XCTAssertTrue(PPRemote.show(path: "/a/Way Maker.pro6", slide: 4).contains(#""slideIndex":"4""#))
    }

    func testParse() {
        XCTAssertEqual(PPRemote.parse(#"{"action":"authenticate","authenticated":1,"error":"","controller":1,"majorVersion":7,"minorVersion":0}"#),
                       .authenticated(ok: true, error: nil, version: "7"))
        XCTAssertEqual(PPRemote.parse(#"{"action":"authenticate","authenticated":0,"error":"Remote application protocol out of date.  Update application","controller":0}"#),
                       .authenticated(ok: false, error: "Remote application protocol out of date.  Update application", version: nil))
        // What 7.4.2 sends: every slide says slideIndex "0", so slides go by order; the slide index is a string.
        let real = #"{"presentationPath":"0:0","action":"presentationCurrent","presentation":{"presentationSlideGroups":[{"groupName":"","groupColor":"","groupSlides":[{"slideEnabled":true,"slideNotes":"","slideText":"one","slideImage":"","slideIndex":"0","slideLabel":"","slideColor":""},{"slideEnabled":true,"slideNotes":"","slideText":"two","slideImage":"","slideIndex":"0","slideLabel":"","slideColor":""}]}],"presentationName":"adsf","presentationHasTimeline":0,"presentationCurrentLocation":"0:0","presentationDestination":0}}"#
        guard case .presentation(let p742)? = PPRemote.parse(real) else { return XCTFail("7.4.2 presentation") }
        XCTAssertEqual(p742.name, "adsf"); XCTAssertEqual(p742.slideCount, 2); XCTAssertEqual(p742.groups[0].slides[1].text, "two")
        XCTAssertEqual(PPRemote.parse(#"{"presentationDestination":0,"action":"presentationSlideIndex","slideIndex":"2"}"#), .slideIndex(2, path: nil))
        XCTAssertTrue(PPRemote.presentationCurrent.contains(#""presentationSlideQuality":0"#))
        XCTAssertTrue(PPRemote.presentationRequest(path: "/a/b.pro").contains(#""presentationSlideQuality":0"#))
        // What ProPresenter 7.4.2 really says to a wrong password.
        XCTAssertEqual(PPRemote.parse(#"{"action":"authenticate","protocol":701,"minorVersion":0,"authenticated":0,"controller":0,"error":"Password is incorrect or remote control is not enabled","majorVersion":7}"#),
                       .authenticated(ok: false, error: "Password is incorrect or remote control is not enabled", version: "7"))
        // 6 sends slideIndex as a number in triggers and as a string in replies.
        XCTAssertEqual(PPRemote.parse(#"{"action":"presentationTriggerIndex","slideIndex":3,"presentationPath":"0:1"}"#), .slideIndex(3, path: "0:1"))
        XCTAssertEqual(PPRemote.parse(#"{"action":"presentationSlideIndex","slideIndex":"2"}"#), .slideIndex(2, path: nil))
        let p = PPRemote.parse("""
        {"action":"presentationCurrent","presentationPath":"/Lib/Way Maker.pro6","presentation":{"presentationName":"Way Maker",
         "presentationSlideGroups":[{"groupName":"Verse 1","groupSlides":[{"slideText":"You are here","slideIndex":"0"},{"slideText":"Moving in our midst","slideIndex":"1"}]},
                                    {"groupName":"Chorus","groupSlides":[{"slideText":"Way maker","slideIndex":"2"}]}]}}
        """)
        guard case .presentation(let pres) = p else { return XCTFail("\(String(describing: p))") }
        XCTAssertEqual(pres.name, "Way Maker")
        XCTAssertEqual(pres.id, "/Lib/Way Maker.pro6")
        var st = PPStatus(presentation: pres, slideIndex: 2)
        XCTAssertEqual(st.groupName, "Chorus")
        XCTAssertEqual(st.text, "Way maker")
        st.slideIndex = 1
        XCTAssertEqual(st.groupName, "Verse 1")
        XCTAssertNil(PPRemote.parse("not json"))
    }
}

final class ProPresenterAPITests: XCTestCase {
    func testRequests() throws {
        XCTAssertEqual(PPAPI.requests(for: .previous, looks: [], macros: []).map(\.path), ["/v1/trigger/previous"])
        XCTAssertEqual(PPAPI.requests(for: .clear(.all), looks: [], macros: []).count, 6)
        let msg = try XCTUnwrap(PPAPI.requests(for: .stageMessage("Hi \"there\""), looks: [], macros: []).first)
        XCTAssertEqual(msg.method, "PUT")
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(msg.body), options: .fragmentsAllowed) as? String, "Hi \"there\"")
        XCTAssertEqual(PPAPI.requests(for: .look("Stream"), looks: [PPItem(id: "u 1", name: "stream")], macros: []).map(\.path),
                       ["/v1/look/u%201/trigger"])
        XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(PPAPI.statusStream.body)) as? [String],
                       ["presentation/current", "presentation/slide_index", "status/slide"])
    }

    func testStream() {
        let chunk1 = Data(#"{"url":"presentation/slide_index","data":{"presentation_index":{"index":4,"presentation_id":{"uuid":"A1","name":"Way Maker","index":0}}}}"#.utf8)
            + Data("\r\n".utf8) + Data(#"{"url":"status/slide","data":{"current":{"text":"Way maker","notes":"","uuid":"x"},"#.utf8)
        var (objs, rest) = PPAPI.splitStream(chunk1)
        XCTAssertEqual(objs.count, 1)
        XCTAssertEqual(PPAPI.update(objs[0]), .slideIndex(4, presentationID: "A1"))
        (objs, rest) = PPAPI.splitStream(rest + Data(#""next":{"text":"Miracle worker","notes":"","uuid":"y"}}}"#.utf8) + Data("\r\n".utf8))
        XCTAssertEqual(objs.count, 1)
        XCTAssertEqual(PPAPI.update(objs[0]), .slideText(current: "Way maker", next: "Miracle worker"))
        XCTAssertTrue(rest.isEmpty)

        let pres = PPAPI.update(["url": "presentation/current", "data": ["presentation": [
            "id": ["uuid": "A1", "name": "Way Maker", "index": 0],
            "groups": [["name": "Verse 1", "slides": [["text": "You are here", "label": ""]]],
                       ["name": "Chorus", "slides": [["text": "Way maker", "label": ""], ["text": "Miracle worker", "label": ""]]]],
        ]]])
        guard case .presentation(let p?) = pres else { return XCTFail("\(String(describing: pres))") }
        XCTAssertEqual(p.id, "A1")
        XCTAssertEqual(p.slideCount, 3)
        XCTAssertEqual(p.group(ofSlide: 2)?.name, "Chorus")
        XCTAssertEqual(PPAPI.update(["url": "presentation/current", "data": ["presentation": NSNull()]]), .presentation(nil))
    }

    func testVersionAndItems() {
        XCTAssertEqual(PPAPI.versionText(Data(#"{"name":"Stage Mac","platform":"mac","os_version":"14.5","host_description":"ProPresenter 7.14","api_version":"v1"}"#.utf8)),
                       "ProPresenter 7.14")
        XCTAssertEqual(PPAPI.items(Data(#"[{"id":{"uuid":"M1","name":"Walk-in","index":0},"color":{}}]"#.utf8)), [PPItem(id: "M1", name: "Walk-in")])
        // What ProPresenter 7.15 really sends: looks with screens, no macros (204, empty body), null group colours,
        // the clock unasked in the stream, and CRLF CRLF between messages.
        XCTAssertEqual(PPAPI.items(Data(#"[{"id":{"uuid":"48E3","name":"Default","index":0},"screens":[{"video_input":true,"media":true,"slide":true,"announcements":true,"props":true,"messages":true,"presentation":"","mask":""}]}]"#.utf8)),
                       [PPItem(id: "48E3", name: "Default")])
        XCTAssertEqual(PPAPI.items(Data()), [])
        let stream = Data(#"{"url":"timer/system_time","data":1796872072}"#.utf8) + Data("\r\n\r\n".utf8)
            + Data(#"{"url":"presentation/current","data":{"presentation":{"id":{"uuid":"6145","name":"test","index":4294967295},"groups":[{"name":"","color":null,"slides":[{"enabled":true,"notes":"","text":"asdf","label":"","size":{"width":1920,"height":1080}},{"enabled":true,"notes":"","text":"two","label":"","size":{"width":1920,"height":1080}}]}],"has_timeline":false,"presentation_path":"/x/test.pro","destination":"presentation"}}}"#.utf8)
            + Data("\r\n\r\n".utf8)
        let (objs, rest) = PPAPI.splitStream(stream)
        XCTAssertEqual(objs.count, 2); XCTAssertTrue(rest.isEmpty)
        XCTAssertNil(PPAPI.update(objs[0]))
        guard case .presentation(let p)? = PPAPI.update(objs[1]) else { return XCTFail("7.15 presentation") }
        XCTAssertEqual(p?.name, "test"); XCTAssertEqual(p?.slideCount, 2); XCTAssertEqual(p?.groups.first?.slides.last?.text, "two")
    }
}

/// Against stand-in ProPresenters, when given (PP_FAKE="api:20652,pro7:20653,pro6:20654", PP_FAKE_PASSWORD): each
/// connects the right way, follows a slide change, and sends commands.
final class ProPresenterClientLiveTests: XCTestCase {
    func testStandIns() throws {
        guard let spec = ProcessInfo.processInfo.environment["PP_FAKE"] else { throw XCTSkip("set PP_FAKE") }
        let password = ProcessInfo.processInfo.environment["PP_FAKE_PASSWORD"] ?? ""
        for entry in spec.split(separator: ",") {
            let parts = entry.split(separator: ":")
            let mode = String(parts[0]), port = Int(parts[1])!
            let want: PPFlavor = mode == "api" ? .api : mode == "pro7" ? .remote7 : .remote6
            let c = ProPresenterClient(host: "127.0.0.1", port: port, password: password, flavor: .auto)
            var sent: [String] = []
            c.onSent = { sent.append($0) }
            c.start()
            wait(until: { c.isConnected && c.status.presentation != nil && c.status.slideIndex != nil }, mode)
            XCTAssertEqual(c.connectedFlavor, want, mode)
            XCTAssertEqual(c.status.presentation?.name, "Way Maker", mode)
            let before = c.status.slideIndex ?? -1
            XCTAssertTrue(c.perform(.next), mode)
            wait(until: { (c.status.slideIndex ?? -1) == before + 1 }, "\(mode) next")
            // The operator moves on in ProPresenter: the client hears it.
            let u = URL(string: "http://127.0.0.1:\(port)/fake/advance")!
            _ = try? Data(contentsOf: u)
            wait(until: { (c.status.slideIndex ?? -1) == before + 2 }, "\(mode) operator")
            XCTAssertNotNil(c.status.groupName, mode)
            XCTAssertTrue(c.perform(.clear(.slide)), mode)
            XCTAssertTrue(c.perform(.stageMessage("Two minutes")), mode)
            if want != .remote6 {
                wait(until: { !c.macros.isEmpty }, "\(mode) macros")
                XCTAssertTrue(c.perform(.macro("walk-in")), mode)
            } else {
                XCTAssertFalse(c.perform(.macro("walk-in")), "6 has no macros")
            }
            wait(until: { sent.count >= (want == .remote6 ? 3 : 4) }, "\(mode) sent")
            print("STANDIN \(mode): \(c.state) group \(c.status.groupName ?? "-") sent \(sent)")
            c.stop()
        }
        // A wrong password is reported, and not retried forever.
        for entry in spec.split(separator: ",") where entry.hasPrefix("pro") {
            let c = ProPresenterClient(host: "127.0.0.1", port: Int(entry.split(separator: ":")[1])!, password: "wrong", flavor: .auto)
            c.start()
            wait(until: { if case .failed = c.state { return true }; return false }, "wrong password")
            print("STANDIN \(entry) wrong password: \(c.state)")
            c.stop()
        }
    }

    private func wait(until ok: () -> Bool, _ what: String, timeout: TimeInterval = 8) {
        let end = Date().addingTimeInterval(timeout)
        while !ok() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(ok(), "timed out: \(what)")
    }
}

final class ProPresenterMatchTests: XCTestCase {
    func testTitles() {
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "Way Maker", song: "Way Maker"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "WAY MAKER (Live) - Leeland", song: "Way Maker"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "03. Goodness Of God | Key B", song: "Goodness of God"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "Great Are You Lord", song: "Great Are You Lord (Live)"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "Holy Forever", song: "Holy Forever"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "Cornerstone", song: "Cornerstone"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "Its Well", song: "It's Well"))
        XCTAssertTrue(PPMatch.titlesMatch(presentation: "Jesus Messiah", song: "Jésus Messiah"))
        XCTAssertFalse(PPMatch.titlesMatch(presentation: "Way Maker", song: "Miracle Worker"))
        XCTAssertFalse(PPMatch.titlesMatch(presentation: "Holy", song: "Holy Forever"))
        XCTAssertFalse(PPMatch.titlesMatch(presentation: "adsf", song: ""))
    }

    func testSections() {
        let chart: [String?] = [nil, "Verse 1", "Chorus", "Verse 2", "Chorus", "Bridge", "Chorus", "Tag"]
        XCTAssertEqual(PPMatch.section(group: "Verse 1", occurrence: 1, in: chart), 1)
        XCTAssertEqual(PPMatch.section(group: "Verse 2", occurrence: 1, in: chart), 3)
        XCTAssertEqual(PPMatch.section(group: "Chorus", occurrence: 1, in: chart), 2)
        XCTAssertEqual(PPMatch.section(group: "Chorus", occurrence: 3, in: chart), 6)
        XCTAssertEqual(PPMatch.section(group: "Chorus", occurrence: 5, in: chart), 6, "more choruses on screen than written: the last")
        XCTAssertEqual(PPMatch.section(group: "BRIDGE", occurrence: 1, in: chart), 5)
        XCTAssertNil(PPMatch.section(group: "Blank", occurrence: 1, in: chart))
        XCTAssertNil(PPMatch.section(group: "", occurrence: 1, in: chart))
        XCTAssertNil(PPMatch.section(group: "Pre-Chorus", occurrence: 1, in: chart))
        // A chart that writes the chorus once and numbers nothing; ProPresenter numbers its verses.
        let plain: [String?] = ["Verse", "Pre-Chorus", "Chorus", "Verse", "Bridge", "Outro"]
        XCTAssertEqual(PPMatch.section(group: "Verse 2", occurrence: 1, in: plain), 3)
        XCTAssertEqual(PPMatch.section(group: "Chorus", occurrence: 2, in: plain), 2)
        XCTAssertEqual(PPMatch.section(group: "PreChorus", occurrence: 1, in: plain), 1)
        XCTAssertEqual(PPMatch.section(group: "Ending", occurrence: 1, in: plain), 5)
        XCTAssertEqual(PPMatch.section(group: "V2", occurrence: 1, in: plain), 3)
        // The chart numbers choruses, ProPresenter doesn't.
        XCTAssertEqual(PPMatch.section(group: "Chorus", occurrence: 2, in: ["Chorus 1", "Verse 2", "Chorus 2"]), 2)
    }

    func testSectionToGroup() {
        let p = PPPresentation(id: "x", name: "Way Maker", groups: [
            PPGroup(name: "Verse 1", slides: [PPSlide(text: "a"), PPSlide(text: "b")]),
            PPGroup(name: "Chorus", slides: [PPSlide(text: "c"), PPSlide(text: "d")]),
            PPGroup(name: "Verse 2", slides: [PPSlide(text: "e")]),
            PPGroup(name: "Chorus", slides: [PPSlide(text: "c"), PPSlide(text: "d")]),
            PPGroup(name: "Blank", slides: [PPSlide(text: "")]),
        ])
        // The chart writes the verses unnumbered and the chorus once.
        let chart: [String?] = [nil, "Intro", "Verse", "Chorus", "Verse", "Instrumental"]
        XCTAssertEqual(PPMatch.group(forSection: 2, labels: chart, in: p), 0)
        XCTAssertEqual(PPMatch.group(forSection: 4, labels: chart, in: p), 2)
        XCTAssertEqual(PPMatch.group(forSection: 3, labels: chart, in: p), 1)
        XCTAssertEqual(PPMatch.group(forSection: 3, labels: chart, in: p, after: 2), 3, "the chorus after verse 2")
        XCTAssertEqual(PPMatch.group(forSection: 3, labels: chart, in: p, after: 3), 1, "past the last: back to the first")
        XCTAssertNil(PPMatch.group(forSection: 1, labels: chart, in: p), "no intro slides")
        XCTAssertNil(PPMatch.group(forSection: 5, labels: chart, in: p))
        XCTAssertEqual(PPMatch.firstSlide(ofGroup: 3, in: p), 5)
    }

    func testGroupPosition() {
        let p = PPPresentation(id: "x", name: "Way Maker", groups: [
            PPGroup(name: "Verse 1", slides: [PPSlide(text: "a"), PPSlide(text: "b")]),
            PPGroup(name: "Chorus", slides: [PPSlide(text: "c")]),
            PPGroup(name: "Verse 2", slides: [PPSlide(text: "d")]),
            PPGroup(name: "chorus", slides: [PPSlide(text: "c"), PPSlide(text: "e")]),
        ])
        XCTAssertEqual(PPMatch.groupPosition(in: p, slide: 1)?.index, 0)
        XCTAssertEqual(PPMatch.groupPosition(in: p, slide: 2)?.occurrence, 1)
        let second = PPMatch.groupPosition(in: p, slide: 5)
        XCTAssertEqual(second?.index, 3); XCTAssertEqual(second?.occurrence, 2)
        XCTAssertNil(PPMatch.groupPosition(in: p, slide: 6))
    }
}
