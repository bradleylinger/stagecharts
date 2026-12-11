import Foundation

/// The profiles that ship inside StageCharts. Numbers are the ones StageCharts 1.1 used, so a rig built from
/// these sends exactly what it did before.
public enum BuiltInProfiles {
    public static let helixNative = "line6.helix-native"
    public static let helixStadium = "line6.helix-stadium-native"
    public static let mc8 = "morningstar.mc8"
    public static let playback = "multitracks.playback"
    public static let stageCharts = "stagecharts.app"

    public static let all: [DeviceProfile] = sources.compactMap { try? DeviceProfile.decode(Data($0.utf8)) }
    public static func profile(_ id: String) -> DeviceProfile? { all.first { $0.id == id } }

    /// Helix Native and Stadium Native share their MIDI numbers: StageCharts maps them in the host
    /// (Native) or writes them into presets (Stadium MIDI CC controls).
    private static func helix(id: String, name: String, extras: String) -> String {
        """
        {
          "id": "\(id)", "name": "\(name)", "maker": "Line 6", "kind": "guitarProcessor", "defaultChannel": 1,
          "settings": [
            { "key": "snapshotCC", "title": "Snapshot CC", "default": 69 },
            { "key": "guitarLevelCC", "title": "Guitar level CC", "default": 14 },
            { "key": "guitarLowCC", "title": "Guitar low CC", "default": 15 },
            { "key": "guitarHighCC", "title": "Guitar high CC", "default": 16 },
            { "key": "switchFirstCC", "title": "Switch 1 CC", "default": 49, "range": [0, 122] }
          ],
          "inputs": [
            { "id": "scene", "title": "Recall snapshot", "message": "cc", "number": "$snapshotCC",
              "value": { "range": [0, 7], "shownFrom": 1 }, "songValue": "scene" },
            { "id": "preset", "title": "Select preset", "message": "programChange", "value": { "range": [0, 127] }, "songValue": "preset" },
            { "id": "switch", "title": "Switch", "repeat": 6, "message": "cc", "number": "$switchFirstCC + n - 1", "value": "toggle" },
            { "id": "knob", "title": "Knob", "repeat": 13, "message": "cc", "number": "n", "value": { "range": [0, 127] } },
            { "id": "guitarLevel", "title": "Guitar level (Knob 14)", "message": "cc", "number": "$guitarLevelCC", "value": { "range": [0, 127] } },
            { "id": "guitarLow", "title": "Guitar low (Knob 15)", "message": "cc", "number": "$guitarLowCC", "value": { "range": [0, 127] } },
            { "id": "guitarHigh", "title": "Guitar high (Knob 16)", "message": "cc", "number": "$guitarHighCC", "value": { "range": [0, 127] } }
          ],
          "outputs": [
            { "id": "switchNames", "title": "Switch names for the song", "message": "extra", "repeat": 6, "extra": "helix.switchNames" }
          ],
          "extras": [\(extras)],
          "verified": { "source": "StageCharts 1.1 mappings (MIDI-mapped in the host or written into presets)" }
        }
        """
    }

    private static let sources: [String] = [
        helix(id: helixNative, name: "Helix Native", extras: #""helix.aiPresets", "helix.guitarEQ", "helix.switchNames""#),
        helix(id: helixStadium, name: "Helix Stadium Native", extras: #""helix.aiPresets", "helix.guitarEQ", "helix.switchNames", "helix.stadium""#),
        """
        {
          "id": "\(mc8)", "name": "Morningstar MC8", "maker": "Morningstar", "kind": "controller",
          "outputs": [
            { "id": "switch", "title": "Switch", "labels": "ABCDEFGHIJKLMNOPQRSTUVWX", "message": "learn" },
            { "id": "expression", "title": "Expression", "repeat": 4, "message": "learn" }
          ],
          "inputs": [
            { "id": "label", "title": "Name a switch", "labels": "ABCDEFGHIJKLMNOPQRSTUVWX", "message": "extra", "extra": "morningstar.label" }
          ],
          "extras": ["morningstar.label"],
          "extraSettings": { "morningstar.sysexModel": 4 },
          "verified": { "source": "Morningstar SysEx API for external applications (model 04 = MC8)", "firmware": "3.13.1" }
        }
        """,
        """
        {
          "id": "\(playback)", "name": "Playback", "maker": "MultiTracks.com", "kind": "backingTracks", "defaultChannel": 3,
          "settings": [
            { "key": "firstCC", "title": "Song 1 CC", "default": 101 }
          ],
          "inputs": [
            { "id": "song", "title": "Open setlist item", "repeat": 27, "message": "cc", "number": "$firstCC + n - 1",
              "value": { "fixed": 127 }, "songValue": "position" }
          ],
          "extras": ["playback.setlistSync"],
          "verified": { "source": "Playback's MIDI mappings, set by the player in Playback (setlist items 1, 2, 3…)" }
        }
        """,
        """
        {
          "id": "\(stageCharts)", "name": "StageCharts", "kind": "stageCharts",
          "outputs": [
            { "id": "songOpened", "title": "Song opened", "message": "event" },
            { "id": "sectionChanged", "title": "Section changed", "message": "event" },
            { "id": "setLoaded", "title": "Set loaded", "message": "event" }
          ],
          "inputs": [
            { "id": "pageDown", "title": "Page down", "message": "action" },
            { "id": "pageUp", "title": "Page up", "message": "action" },
            { "id": "nextSection", "title": "Next section", "message": "action" },
            { "id": "previousSection", "title": "Previous section", "message": "action" },
            { "id": "nextSong", "title": "Next song", "message": "action" },
            { "id": "previousSong", "title": "Previous song", "message": "action" },
            { "id": "keyUp", "title": "Key up ½ step", "message": "action" },
            { "id": "keyDown", "title": "Key down ½ step", "message": "action" },
            { "id": "scrollPosition", "title": "Scroll position", "message": "action", "value": { "range": [0, 127] } },
            { "id": "scrollKnob", "title": "Scroll knob", "message": "action" },
            { "id": "goToSection", "title": "Go to section", "message": "action", "value": { "range": [1, 127] } },
            { "id": "clickStartStop", "title": "Click start / stop", "message": "action" },
            { "id": "tapTempo", "title": "Tap tempo", "message": "action" },
            { "id": "padOnOff", "title": "Pad on / off", "message": "action" },
            { "id": "padEngage", "title": "Pad: change to the new key", "message": "action" },
            { "id": "autoscroll", "title": "Autoscroll start / stop", "message": "action" },
            { "id": "trackStartStop", "title": "Backing track play / stop", "message": "action" }
          ]
        }
        """,
    ]
}
