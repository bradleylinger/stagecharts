#if DEBUG
import Foundation
import AVFoundation
import ChordProKit

/// Testing (-safetySelfTest): backups, song history, unreadable settings, whole-library restore, and the backing
/// track mixed with the click. Writes Documents/safety-test.txt. Runs on the simulator's library only.
@MainActor
enum SafetySelfTest {
    static func run(library: SongLibrary, midi: MIDIController) async {
        var out: [String] = []
        func check(_ ok: Bool, _ what: String) { out.append((ok ? "PASS " : "FAIL ") + what) }
        let backups = LibraryBackups.shared
        backups.attach(library)

        // 1. A backup now.
        let before = backups.list.count
        let b1 = backups.backUpNow(reason: "Self-test", force: true)
        check(b1 != nil && backups.list.count == before + 1 && (b1?.songs ?? 0) == library.songs.count,
              "backup made: \(b1?.songs ?? -1) songs (library \(library.songs.count)), \(b1?.sets ?? -1) sets")

        // 2. A key change is stamped.
        guard let song = library.songs.first(where: { $0.song.key != nil && $0.song.source.isTransposable }) else {
            out.append("FAIL no transposable song"); write(out); return
        }
        let original = library.settings(for: song.id)
        library.update(song.id) { $0.semitones = (original.semitones + 3) % 12 }
        let stamp = library.settings(for: song.id).keySet
        check(stamp?.source == .you && stamp?.by == SongLibrary.deviceName, "key change stamped: \(stamp?.sentence ?? "none")")

        // 3. Song history finds the earlier key; restoring it puts it back, stamped as restored.
        let versions = await backups.versions(of: song.id)
        let v = versions.first { $0.settings?.semitones == original.semitones || ($0.settings == nil && original.semitones == 0) }
        check(v != nil, "history has the version before the change (\(versions.count) versions)")
        if let v { backups.restore(v, songID: song.id) }
        let restored = library.settings(for: song.id)
        check(restored.semitones == original.semitones && restored.keySet?.source == .restore,
              "song restored: semitones \(restored.semitones) (was \(original.semitones)), \(restored.keySet?.sentence ?? "no stamp")")

        // 4. A damaged song-settings.json: the backup's copy is used and the bad file kept aside.
        let settingsURL = library.base.appendingPathComponent("song-settings.json")
        let good = try? Data(contentsOf: settingsURL)
        let count = library.settings.count
        try? Data("{ not json".utf8).write(to: settingsURL)
        library.lastError = nil
        library.reloadAll()
        let aside = ((try? FileManager.default.contentsOfDirectory(atPath: LibraryBackups.root.path)) ?? []).contains { $0.hasPrefix("song-settings unreadable") }
        check(library.settings.count == count && library.lastError != nil && aside && !library.unreadable.contains("song-settings.json"),
              "damaged settings recovered from the backup (\(library.settings.count)/\(count) songs' settings, kept aside: \(aside))")
        if let good { try? good.write(to: settingsURL) }
        library.reloadAll()
        library.lastError = nil

        // 5. Deleting a song backs up first; restoring that backup brings it back (and backs up again first).
        let victim = library.songs.last!
        let n = library.songs.count, listBefore = backups.list.count
        library.delete([victim.id])
        let deleteBackup = backups.list.first
        check(library.songs.count == n - 1 && backups.list.count == listBefore + 1 && deleteBackup?.reason.hasPrefix("Before deleting") == true,
              "delete backed up first: \(deleteBackup?.reason ?? "-")")
        if let deleteBackup { try? backups.restore(deleteBackup) }
        check(library.song(id: victim.id) != nil && library.songs.count == n && backups.list.first?.reason.hasPrefix("Before restoring") == true,
              "whole-library restore brought “\(victim.song.title)” back; newest backup: \(backups.list.first?.reason ?? "-")")

        // 6. Backing track: decoded at the output rate; click follows its beats; split routing.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-track.caf")
        do {
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            let f = try AVAudioFile(forWriting: tmp, settings: fmt.settings)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44_100 * 3)!
            buf.frameLength = 44_100 * 3
            for i in 0..<Int(buf.frameLength) {
                buf.floatChannelData![0][i] = Float(sin(2 * .pi * 220 * Double(i) / 44_100) * 0.5)
                buf.floatChannelData![1][i] = Float(sin(2 * .pi * 330 * Double(i) / 44_100) * 0.5)
            }
            try f.write(from: buf)
        } catch { out.append("FAIL writing a test track: \(error)") }
        do {
            let t = try TrackBuffer.load(tmp, rate: 48_000)
            check(abs(t.seconds - 3) < 0.01, String(format: "track decoded: %.3f s at %.0f Hz", t.seconds, t.rate))
            let r = StageAudio.debugTrackRender(t, bpm: 120, firstBeat: 0.5, routing: .clickLeft, seconds: 3.5, link: midi.link)
            // 120 BPM, beat 1 at 0.5 s: clicks at 0 (the beat before), 0.5, 1.0… = every 24 000 samples.
            let expected = (0..<r.onsets.count).map { $0 * 24_000 }
            let off = zip(r.onsets, expected).map { abs($0 - $1) }.max() ?? 99
            check(r.onsets.count >= 6 && off <= 2, "click on the track's beats: \(r.onsets.prefix(7)) (worst \(off) samples off)")
            check(r.ended, "track stopped at its end")
            let together = StageAudio.debugTrackRender(t, bpm: 120, firstBeat: 0, routing: .together, seconds: 1, link: midi.link)
            check(together.peaks[0] > 0.2 && together.peaks[1] > 0.2, String(format: "together: both sides (%.2f, %.2f)", together.peaks[0], together.peaks[1]))
            check(r.peaks[1] > 0.2, String(format: "click left, track right: right side has the track (%.2f)", r.peaks[1]))
        } catch { out.append("FAIL loading the test track: \(error)") }
        try? FileManager.default.removeItem(at: tmp)

        // 7. Autoscroll length: {duration}, the song's own, the track's.
        check(AutoScroller.parseDuration("3:45") == 225 && AutoScroller.parseDuration("200") == 200 && AutoScroller.parseDuration("x") == nil,
              "durations parse")
        var s = SongSettings(); s.scrollSeconds = 99
        check(AutoScroller.seconds(settings: s, song: song.song, trackSeconds: 180) == 99
              && AutoScroller.seconds(settings: SongSettings(), song: ChordProSong("{title: X}"), trackSeconds: 180) == 180
              && AutoScroller.seconds(settings: SongSettings(), song: ChordProSong("{title: X}\n{duration: 4:00}"), trackSeconds: 180) == 240,
              "scroll length: song's own, then {duration}, then the track's")

        // 8. Pedal keys and the bump guard.
        var raw = PedalKeys.setting(.pageDown, for: .right, in: "")
        raw = PedalKeys.setting(.nothing, for: .up, in: raw)
        check(PedalKeys.action(for: .right, in: raw) == .pageDown && PedalKeys.action(for: .up, in: raw) == .nothing
              && PedalKeys.action(for: .down, in: raw) == .nextSection, "pedal keys: \(raw)")
        UserDefaults.standard.set(0.5, forKey: PedalGuard.storageKey)
        let first = PedalGuard.allow(), second = PedalGuard.allow()
        UserDefaults.standard.set(0.0, forKey: PedalGuard.storageKey)
        check(first && !second, "bump guard ignores a second press within ½ s")

        // 9. iPadOS update advice: matching versions.
        check(OSUpdates.covers([26], [26, 6, 1]) && !OSUpdates.covers([26, 6], [26, 5]) && OSUpdates.isNewer([27], than: [26, 6, 1])
              && !OSUpdates.isNewer([26], than: [26, 6]) && !OSUpdates.isNewer([27], than: [27, 1]), "version matching")
        check(OSUpdates.shared.file != nil, "compat.json loaded (updated \(OSUpdates.shared.file?.updated ?? "-"))")
        out.append("INFO this system: \(OSUpdates.osName) \(OSUpdates.currentVersion) → \(OSUpdates.shared.current.title); message: \(OSUpdates.shared.message?.text ?? "none")")

        // 10. The web viewer: the code page, the viewer with the code, the chart, the set list and the event stream.
        let stage = OnStage.shared
        stage.library = library
        if let set = library.setLists.first, let item = set.items.first(where: { !$0.isMoment }) {
            stage.show(songID: item.songID, semitones: 2, capo: 0, setID: set.id, itemID: item.id)
        } else {
            stage.show(songID: song.id, semitones: 2, capo: 0, setID: nil, itemID: nil)
        }
        let web = WebViewer.shared
        let wasOn = web.enabled
        web.enabled = true
        for _ in 0..<40 where web.port == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if let port = web.port {
            let base = "http://127.0.0.1:\(port)"
            func get(_ path: String, cookie: String? = nil) async -> (Int, String, [AnyHashable: Any]) {
                var req = URLRequest(url: URL(string: base + path)!, timeoutInterval: 5)
                req.httpShouldHandleCookies = false
                if let cookie { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
                guard let (d, r) = try? await URLSession.shared.data(for: req), let h = r as? HTTPURLResponse else { return (0, "", [:]) }
                return (h.statusCode, String(data: d, encoding: .utf8) ?? "", h.allHeaderFields)
            }
            let noCode = await get("/")
            check(noCode.0 == 200 && noCode.1.contains("Enter the code"), "web: asks for the code")
            let wrong = await get("/?k=0000")
            check(wrong.0 == 403, "web: wrong code refused")
            let page = await get("/?k=\(web.code)")
            let setCookie = page.2["Set-Cookie"] as? String ?? ""
            check(page.0 == 200 && page.1.contains("EventSource") && setCookie.contains("sc_k=\(web.code)"), "web: viewer page with the code, cookie set")
            let cookie = "sc_k=\(web.code)"
            let chart = await get("/song?capo=0", cookie: cookie)
            let title = stage.file?.song.title ?? "?"
            check(chart.0 == 200 && chart.1.contains(ChordProHTML.escape(title)), "web: chart of “\(title)” (\(chart.1.count) bytes)")
            if let k = stage.file?.song.key?.transposed(by: 2) { check(chart.1.contains("Key \(k.description)"), "web: in the set's key (\(k.description))") }
            let capo = await get("/song?capo=2", cookie: cookie)
            check(capo.1.contains("capo 2"), "web: capo for one viewer")
            let blocked = await get("/song")
            check(blocked.0 == 403, "web: chart needs the code")
            let setPage = await get("/set", cookie: cookie)
            check(setPage.0 == 200, "web: set list (\(setPage.1.prefix(60)))")
            // The event stream: read its first event.
            var events = ""
            let req = { () -> URLRequest in var r = URLRequest(url: URL(string: base + "/events")!, timeoutInterval: 5); r.setValue(cookie, forHTTPHeaderField: "Cookie"); return r }()
            if let (bytes, _) = try? await URLSession.shared.bytes(for: req) {
                do { for try await line in bytes.lines { events += line + "\n"; if line.hasPrefix("data:") { break } } } catch {}
            }
            check(events.contains("\"rev\"") && web.viewers >= 0, "web: event stream (\(events.split(separator: "\n").last ?? ""))")
            out.append("INFO web viewer at \(web.urls().first ?? "no network address")")
        } else {
            out.append("FAIL web viewer didn't start: \(web.problem ?? "-")")
        }
        web.enabled = wasOn

        // 11. Stage display lyrics: words only.
        if let s = stage.chart()?.sections.first(where: { !OnStage.lyrics(of: $0).isEmpty }) {
            let words = OnStage.lyrics(of: s)
            check(!words.contains("[") && !words.contains("|"), "stage lyrics: \(words.prefix(50).replacingOccurrences(of: "\n", with: " / "))")
        }

        // 12. Help articles.
        let help = HelpLibrary.articles
        check(!help.isEmpty, "help: \(help.count) articles")
        let hits = HelpLibrary.search("how do I turn pages with my foot pedal")
        check(!help.isEmpty ? !hits.isEmpty : true, "help search “pedal”: \(hits.prefix(3).map(\.title))")

        write(out)
    }

    private static func write(_ lines: [String]) {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("safety-test.txt")
        try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}
#endif
