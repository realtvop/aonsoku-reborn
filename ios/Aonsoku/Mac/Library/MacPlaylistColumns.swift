import SwiftUI

/// Measures the playlist's content column, independently of the sidebar.
struct MacPlaylistColumns: Equatable, Sendable {
    let artistWidth: CGFloat?
    let albumWidth: CGFloat?
    let showsPlaybackDetails: Bool

    init(width: CGFloat) {
        artistWidth = width >= 820 ? (width * 0.22).rounded() : nil
        albumWidth = width >= 1180 ? (width * 0.26).rounded() : nil
        showsPlaybackDetails = width >= 1440
    }

    func subtitle(album: String, artist: String) -> String? {
        let parts = [albumWidth == nil ? album : "", artistWidth == nil ? artist : ""]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Both the headings and song rows use these tracks so their columns line up.
struct MacPlaylistColumnsRow<Title: View, Status: View, Duration: View>: View {
    let columns: MacPlaylistColumns
    let artist: String
    let album: String
    let plays: String
    let quality: String
    let metadataStyle: AnyShapeStyle
    @ViewBuilder let title: Title
    @ViewBuilder let status: Status
    @ViewBuilder let duration: Duration

    var body: some View {
        HStack(spacing: 12) {
            title
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            if let width = columns.artistWidth {
                cell(artist, width: width)
            }
            if let width = columns.albumWidth {
                cell(album, width: width)
            }
            if columns.showsPlaybackDetails {
                cell(plays, width: 60, alignment: .trailing)
                    .monospacedDigit()
                cell(quality, width: 112)
            }
            status
                .frame(width: 16)
            duration
                .frame(width: 58, alignment: .trailing)
        }
    }

    private func cell(_ text: String, width: CGFloat, alignment: Alignment = .leading) -> some View {
        Text(text)
            .foregroundStyle(metadataStyle)
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
    }
}
