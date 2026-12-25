import AppKit
import MiniDeckCore

// Small observable pieces kept apart from PlayerModel. With ObservableObject, any change to
// any @Published property rebuilds every view that watches the object. These change often
// (on every mouse move, hover or scroll step), so each is watched only by the view showing it.
// (Plain ObservableObjects: the @Observable macro doesn't build with the Command Line Tools.)

/// One value, for state like a hover or a drag.
@MainActor final class Observed<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

/// Music's volume as shown in the player, and whether its slider is open.
@MainActor final class VolumeState: ObservableObject {
    @Published var level: Double = 50
    @Published var showPopover = false
}

/// The playlist picker popover: the playlists, the search, and the highlighted row.
@MainActor final class PlaylistPicker: ObservableObject {
    struct Match: Identifiable {
        let playlist: Playlist
        /// Positions of the letters the search matched, in the playlist's name.
        let hits: [Int]
        var id: String { playlist.id }
    }

    @Published var isOpen = false {
        didSet {
            guard isOpen, !oldValue else { return }
            pointerAtLastHover = NSEvent.mouseLocation   // a row under the still pointer isn't a hover
            // The search field makes MiniDeck the active app to get the typing; remember who was.
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front == NSRunningApplication.current ? nil : front
            onOpen?()
        }
    }
    private var previousApp: NSRunningApplication?

    /// Close after a pick or Esc, and give the keyboard back to the app that had it. (When the
    /// popover closes because of a click elsewhere, that click already chose the active app.)
    func close() {
        isOpen = false
        if let app = previousApp, NSApp.isActive { app.activate() }
        previousApp = nil
    }
    @Published var playlists: [Playlist] {
        didSet {
            refilter()
            selectedID = PickerSelection.refreshed(selectedID, in: filtered.map(\.id))
        }
    }
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            refilter()
            selectedID = filtered.first?.id
        }
    }
    /// The highlighted playlist.
    @Published var selectedID: String?
    /// Playlists matching `query`, best first. Recomputed only when the query or the list changes.
    @Published private(set) var filtered: [Match] = []
    /// Set by the model: runs each time the popover opens.
    var onOpen: (() -> Void)?

    init(playlists: [Playlist]) {
        self.playlists = playlists
        refilter()
    }

    var selected: Playlist? {
        filtered.first { $0.id == selectedID }?.playlist
    }

    func move(_ d: Int) {
        selectedID = PickerSelection.moved(selectedID, by: d, in: filtered.map(\.id))
        pointerAtLastHover = NSEvent.mouseLocation
    }

    /// Where the pointer was when the selection last followed it (or moved by keyboard).
    private var pointerAtLastHover: NSPoint?

    /// A playlist's row came under the pointer. Follow it only if the pointer moved: when the list
    /// scrolls to keep the keyboard's selection in view, rows also pass under a still pointer.
    func hovered(_ id: String) {
        let p = NSEvent.mouseLocation
        guard p != pointerAtLastHover else { return }
        pointerAtLastHover = p
        if selectedID != id { selectedID = id }
    }

    private func refilter() {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { filtered = playlists.map { Match(playlist: $0, hits: []) }; return }
        filtered = playlists.enumerated()
            .compactMap { i, p in Fuzzy.match(q, p.name).map { (i, p, $0.score, $0.hits) } }
            .sorted { $0.2 != $1.2 ? $0.2 > $1.2 : $0.0 < $1.0 }
            .map { Match(playlist: $0.1, hits: $0.3) }
    }
}
