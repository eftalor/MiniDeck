import SwiftUI

struct QueueTrack: Identifiable, Codable, Equatable, Sendable {
    let id: Int          // position in the playlist (0-based); unique even if a song repeats
    let trackID: String  // Music persistent ID
    let name: String
    let artist: String
}

/// The current playlist's songs, with the playing one highlighted and kept in view.
///
/// It takes plain values instead of watching PlayerModel, and is Equatable (used with
/// `.equatable()`), so SwiftUI only rebuilds it when the list, the current song or the play
/// state changes: not on every volume step, progress drag or hover elsewhere in the player.
struct TrackListView: View, Equatable {
    let tracks: [QueueTrack]
    /// Index in `tracks` of the song Music is on, if it's in this list.
    let current: Int?
    let isPlaying: Bool
    let inPlaylist: Bool
    let onPlay: (QueueTrack) -> Void

    // `onPlay` is left out: it always calls the same model method.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.tracks == b.tracks && a.current == b.current && a.isPlaying == b.isPlaying && a.inPlaylist == b.inPlaylist
    }

    var body: some View {
        if tracks.isEmpty {
            Text(inPlaylist ? "Loading songs…" : "Not playing from a playlist")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tracks) { t in row(t, current: t.id == current).id(t.id) }
                    }
                    .padding(.vertical, 4)
                }
                .onAppear {
                    DispatchQueue.main.async { scroll(proxy, animated: false) }
                }
                .onChange(of: current) { scroll(proxy, animated: true) }
            }
            .accessibilityLabel("Songs in this playlist")
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let i = current else { return }
        withAnimation(animated ? .easeInOut(duration: 0.35) : nil) {
            proxy.scrollTo(i, anchor: .center)
        }
    }

    private func row(_ t: QueueTrack, current: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if current {
                    Image(systemName: isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
                } else {
                    Text("\(t.id + 1)").monospacedDigit()
                }
            }
            .font(.system(size: 9))
            .foregroundStyle(current ? Color.accentColor : Color.secondary)
            .frame(width: 26, alignment: .trailing)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(t.name)
                    .font(.system(size: 11, weight: current ? .semibold : .regular))
                    .lineLimit(1)
                if !t.artist.isEmpty {
                    Text(t.artist).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(current ? Color.accentColor.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { onPlay(t) }
        // VoiceOver: one element per song ("3. Name, Artist"), activated with VO-Space.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(t.artist.isEmpty ? "\(t.id + 1). \(t.name)" : "\(t.id + 1). \(t.name), \(t.artist)")
        .accessibilityValue(current ? (isPlaying ? "Playing" : "Current song") : "")
        .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Plays this song")
        .accessibilityAction { onPlay(t) }
    }
}
