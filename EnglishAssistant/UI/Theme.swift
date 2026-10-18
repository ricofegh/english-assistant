import SwiftUI

/// Proof-mark palette: corrections are written in a copy editor's blue pencil over a dim studio slate.
enum Theme {
    static let slate = Color(red: 0x1C / 255, green: 0x26 / 255, blue: 0x30 / 255)
    static let slateRaised = Color(red: 0x26 / 255, green: 0x32 / 255, blue: 0x3D / 255)
    static let paper = Color(red: 0xEE / 255, green: 0xF2 / 255, blue: 0xF4 / 255)
    static let muted = Color(red: 0x7D / 255, green: 0x8C / 255, blue: 0x97 / 255)
    static let pencil = Color(red: 0x7D / 255, green: 0xB9 / 255, blue: 0xE8 / 255)
    static let cue = Color(red: 0xF2 / 255, green: 0xB5 / 255, blue: 0x44 / 255)
    static let alert = Color(red: 0xE8 / 255, green: 0x73 / 255, blue: 0x5F / 255)

    /// Spoken language (fixes, phrasings) is set in New York, like a script.
    static func script(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}
