import AppKit
import SwiftUI

enum MenuBarIcon {
    static func image(scouting: Bool, updateReady: Bool = false, basket: Int = 0, collecting: Bool = false) -> NSImage {
        let renderer = ImageRenderer(content: HStack(spacing: 3) {
            MenuBarGlyph(scouting: scouting, updateReady: updateReady)
            if collecting {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(scouting ? Color(hex: 0xFF5A3C) : Color.black)
            }
            if basket > 0 {
                Text("\(basket)")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(scouting ? Color(hex: 0xFF5A3C) : Color.black)
                    .fixedSize()
            }
        })
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Scout")!
        image.isTemplate = !scouting
        image.accessibilityDescription = (scouting ? "Scout is scouting" : "Scout") + (updateReady ? ", update available" : "") + (collecting ? ", Dogfood mode on" : "") + (basket > 0 ? ", \(basket) in the basket" : "")
        return image
    }
}

struct MenuBarGlyph: View {
    var scouting: Bool
    var updateReady = false

    var body: some View {
        let ink = scouting ? Color(hex: 0xFF5A3C) : Color.black
        ZStack {
            Circle()
                .fill(ink.opacity(scouting ? 0.4 : 0.22))
                .frame(width: 17, height: 17)
                .blur(radius: 1.4)
            Circle()
                .strokeBorder(ink.opacity(0.7), lineWidth: 1.6)
                .frame(width: 15, height: 15)
            Circle()
                .fill(ink)
                .frame(width: 7.5, height: 7.5)
                .offset(x: -0.6, y: 0.7)
        }
        .frame(width: 18, height: 18)
        .overlay(alignment: .topTrailing) {
            if updateReady {
                Circle()
                    .fill(Color.black)
                    .frame(width: 8, height: 8)
                    .blendMode(.destinationOut)
                    .overlay(Circle().fill(ink).frame(width: 5, height: 5))
            }
        }
        .compositingGroup()
    }
}
