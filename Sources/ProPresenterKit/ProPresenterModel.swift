import Foundation

/// Something StageCharts asks ProPresenter to do (from a MIDI mapping or a button).
public enum PPCommand: Codable, Hashable {
    case next, previous
    case clear(PPClearLayer)
    case stageMessage(String)
    case hideStageMessage
    /// A look or a macro, by name (ids differ between computers; names are what people see). ProPresenter 7.
    case look(String)
    case macro(String)

    public var summary: String {
        switch self {
        case .next: return "Next slide"
        case .previous: return "Previous slide"
        case .clear(let l): return l.title
        case .stageMessage(let t): return t.isEmpty ? "Stage message" : "Stage message “\(t)”"
        case .hideStageMessage: return "Hide the stage message"
        case .look(let n): return n.isEmpty ? "Look" : "Look “\(n)”"
        case .macro(let n): return n.isEmpty ? "Macro" : "Macro “\(n)”"
        }
    }

    /// Looks and macros came in ProPresenter 7.
    public var needsPro7: Bool {
        switch self { case .look, .macro: return true; default: return false }
    }
}

public enum PPClearLayer: String, Codable, CaseIterable, Hashable {
    case all, slide, media, props, messages, audio

    public var title: String {
        switch self {
        case .all: return "Clear everything"
        case .slide: return "Clear the slide (lyrics)"
        case .media: return "Clear media"
        case .props: return "Clear props"
        case .messages: return "Clear messages"
        case .audio: return "Clear audio"
        }
    }
}

/// A presentation's slides, grouped as in ProPresenter (Verse 1, Chorus…).
public struct PPPresentation: Equatable {
    public var id: String              // ProPresenter 7.9+: its UUID; older: its file path
    public var name: String
    public var groups: [PPGroup]
    public init(id: String, name: String, groups: [PPGroup]) { self.id = id; self.name = name; self.groups = groups }

    public var slideCount: Int { groups.reduce(0) { $0 + $1.slides.count } }

    /// The group slide `index` (counted through the whole presentation) is in.
    public func group(ofSlide index: Int) -> PPGroup? {
        var n = index
        for g in groups {
            if n < g.slides.count { return g }
            n -= g.slides.count
        }
        return nil
    }

    public func slide(_ index: Int) -> PPSlide? {
        var n = index
        for g in groups {
            if n < g.slides.count { return g.slides[n] }
            n -= g.slides.count
        }
        return nil
    }
}

public struct PPGroup: Equatable {
    public var name: String
    public var slides: [PPSlide]
    public init(name: String, slides: [PPSlide]) { self.name = name; self.slides = slides }
}

public struct PPSlide: Equatable {
    public var text: String
    public var label: String
    public init(text: String, label: String = "") { self.text = text; self.label = label }
}

/// A look or macro ProPresenter has.
public struct PPItem: Equatable, Hashable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// What's on screen.
public struct PPStatus: Equatable {
    public var presentation: PPPresentation?
    public var slideIndex: Int?
    public var currentText: String?
    public var nextText: String?
    public init(presentation: PPPresentation? = nil, slideIndex: Int? = nil, currentText: String? = nil, nextText: String? = nil) {
        self.presentation = presentation; self.slideIndex = slideIndex; self.currentText = currentText; self.nextText = nextText
    }

    /// The slide group showing (Verse 1, Chorus…).
    public var groupName: String? { slideIndex.flatMap { presentation?.group(ofSlide: $0)?.name } }
    /// The slide's text: from ProPresenter's slide status, else the presentation.
    public var text: String? { currentText ?? slideIndex.flatMap { presentation?.slide($0)?.text } }
}

/// How StageCharts talks to a ProPresenter.
public enum PPFlavor: String, Codable, CaseIterable {
    /// Work it out: the 7.9+ API if it answers, else the Remote connection as 7, then as 6.
    case auto
    /// ProPresenter 7.9 and later, including 17 on (7 renamed when it went subscription; 22 by late 2026): its network API.
    case api
    /// ProPresenter 7.0–7.8 (or 7.9+ with only Remote on): the Remote connection, protocol 701.
    case remote7
    /// ProPresenter 6: the Remote connection, protocol 600.
    case remote6

    public var title: String {
        switch self {
        case .auto: return "Work it out"
        case .api: return "ProPresenter 7.9 or later (and 17 on)"
        case .remote7: return "ProPresenter 7.0–7.8"
        case .remote6: return "ProPresenter 6"
        }
    }
}
