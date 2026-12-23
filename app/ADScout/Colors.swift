import SwiftUI

extension Color {
    /// The green used for watched checkmarks. System green
    /// is only about 2.2:1 on light backgrounds, so light
    /// mode uses a deeper green (#1E7B34 — 5.3:1 on white,
    /// 4.8:1 on the light grouped background). Dark mode
    /// keeps system green, which is already strong there.
    /// The word "Watched" always sits beside the checkmark;
    /// this just makes the symbol itself easier to spot.
    static let watchedGreen = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.systemGreen
            : UIColor(red: 0.118, green: 0.482, blue: 0.204, alpha: 1)
    })
}
