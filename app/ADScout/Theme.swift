import SwiftUI

// MARK: - Yapbuster visual theme (2.7 "sighted polish")
//
// The video-store-at-night palette from design/DESIGN.md.
// This file is the ONLY place the brand colors live, and
// everything in it is decoration: no view in this file
// carries information that isn't also in text somewhere
// on the same screen, and every component here is hidden
// from VoiceOver — the accessibility tree is exactly the
// one 2.6 built.

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

enum Theme {
    /// Page background: near-black with a blue breath.
    static let midnight = Color(hex: 0x0E0F13)
    /// Cards and sheets.
    static let surface = Color(hex: 0x171A21)
    /// Raised rows and chips.
    static let raised = Color(hex: 0x1F232E)
    /// Marquee Gold: play buttons, progress, the AD badge,
    /// selected tab. The one accent that matters.
    static let gold = Color(hex: 0xFFC531)
    /// Near-black text that sits on gold.
    static let onGold = Color(hex: 0x161513)
    /// Primary text: warm white.
    static let paper = Color(hex: 0xF5F1E8)
    /// Secondary text.
    static let muted = Color(hex: 0x9AA3B2)
    /// Rewind Teal: links and success, used sparingly.
    static let teal = Color(hex: 0x2DD4BF)
    /// Destructive only, never decoration.
    static let danger = Color(hex: 0xFF6B5E)
}

extension View {
    /// The standard screen dressing: Midnight behind the
    /// scroll view (the system scroll background hidden so
    /// the brand color shows) and a Midnight nav bar.
    /// Purely visual — it touches no content.
    func yapScreen() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.midnight)
            .toolbarBackground(Theme.midnight, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

// MARK: - AD badge

/// The gold ticket-stub pill that marks content with
/// audio description. It always rides on a poster whose
/// row or card already says the same thing in text —
/// the badge is the glance, never the only word.
struct ADBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            // The stub's perforation: two pin-holes down
            // the leading edge.
            VStack(spacing: 2) {
                Circle().frame(width: 3, height: 3)
                Circle().frame(width: 3, height: 3)
            }
            Text("AD")
                .font(.caption2)
                .fontWeight(.black)
        }
        .foregroundStyle(Theme.onGold)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Theme.gold, in: Capsule())
        .accessibilityHidden(true)
    }
}

// MARK: - Poster artwork

/// TMDB artwork for a title, or — when the bridge sent
/// no artwork (the common case until the bridge passes
/// poster paths through) — a designed placeholder: a
/// deep gradient study keyed to the title, with the
/// title set on it, exactly as the design mockup drew
/// it. Decorative only; the view is hidden from
/// VoiceOver and every surface that shows one also
/// names the title in real text.
struct PosterImage: View {
    /// A TMDB path ("/abc.jpg"), a full URL, or nil.
    var path: String?
    var title: String
    /// Width ÷ height: 2/3 posters, 16/9 backdrops/stills.
    var aspect: CGFloat = 2.0 / 3.0
    /// Fixed width; nil = fill the width on offer.
    var width: CGFloat? = nil
    /// Show the gold AD badge in the top-trailing corner.
    var badge: Bool = false
    /// Placeholder caption style: the full title (rails,
    /// backdrops) or just initials (small list thumbs).
    var placeholderText: PlaceholderText = .title

    enum PlaceholderText { case title, initials }

    var body: some View {
        ZStack {
            placeholder
            if let url = Self.imageURL(path) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    default:
                        // Loading or failed: the gradient
                        // study underneath shows through.
                        Color.clear
                    }
                }
            }
        }
        .frame(width: width)
        .aspectRatio(aspect, contentMode: .fit)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if badge {
                ADBadge()
                    .padding(4)
            }
        }
        .accessibilityHidden(true)
    }

    /// The gradient study under (or instead of) the art:
    /// two deep colors picked deterministically from the
    /// title, so a shelf of placeholders still reads as a
    /// shelf of different movies.
    private var placeholder: some View {
        let pair = Self.palette(for: title)
        return ZStack {
            LinearGradient(colors: [pair.0, pair.1],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(placeholderLabel)
                .font(placeholderText == .title ? .caption : .headline)
                .fontWeight(.bold)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(placeholderText == .title ? 3 : 1)
                .padding(6)
                .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        }
    }

    private var placeholderLabel: String {
        switch placeholderText {
        case .title:
            return title
        case .initials:
            let words = title.split(separator: " ")
            let first = words.first.map { String($0.prefix(1)) } ?? ""
            let second = words.dropFirst().first.map { String($0.prefix(1)) } ?? ""
            return (first + second).uppercased()
        }
    }

    /// TMDB image URL for a path at the size this app
    /// asks for (w500 covers posters and backdrops at
    /// rail/row sizes). Full URLs pass through untouched,
    /// so a future bridge that sends complete URLs works
    /// without an app change.
    static func imageURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        let clean = path.hasPrefix("/") ? path : "/" + path
        return URL(string: "https://image.tmdb.org/t/p/w500" + clean)
    }

    /// Deep gradient pairs, in the mockup's spirit:
    /// burgundy, forest, navy, plum, bronze, teal-dark,
    /// slate, wine.
    private static let pairs: [(Color, Color)] = [
        (Color(hex: 0x7A1F2B), Color(hex: 0x2B0F1E)),
        (Color(hex: 0x14532D), Color(hex: 0x0A1F14)),
        (Color(hex: 0x1E3A5F), Color(hex: 0x0B1220)),
        (Color(hex: 0x5B21B6), Color(hex: 0x170B33)),
        (Color(hex: 0x92400E), Color(hex: 0x241102)),
        (Color(hex: 0x0F766E), Color(hex: 0x04201D)),
        (Color(hex: 0x334155), Color(hex: 0x0B1120)),
        (Color(hex: 0x831843), Color(hex: 0x20040F)),
    ]

    static func palette(for title: String) -> (Color, Color) {
        var hash: UInt64 = 5381
        for byte in title.utf8 { hash = hash &* 33 &+ UInt64(byte) }
        return pairs[Int(hash % UInt64(pairs.count))]
    }
}

// MARK: - Progress

/// A 4pt gold progress bar. Always decorative: the
/// time-left or minutes-played text beside it in the
/// row says the same thing in words.
struct GoldProgressBar: View {
    /// 0...1; values outside are clamped.
    var fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.raised)
                Capsule()
                    .fill(Theme.gold)
                    .frame(width: geo.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

// MARK: - Poster rail card

/// One card in a Home rail: poster, title, one meta
/// line. Used as a NavigationLink label — the link
/// itself carries the accessibility label, and this
/// card's text is the same words sighted users read.
struct PosterCard: View {
    var title: String
    var path: String?
    var meta: String?
    var badge: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PosterImage(path: path, title: title, width: 92, badge: badge)
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(Theme.paper)
                .lineLimit(2)
                .frame(width: 92, alignment: .leading)
            if let meta {
                Text(meta)
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(2)
                    .frame(width: 92, alignment: .leading)
            }
        }
    }
}
