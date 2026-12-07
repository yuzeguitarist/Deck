// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Sidebar and header icon: a rounded tile with a symbol, or the app icon for About.
struct SettingsTabIcon: View {
    let tab: SettingsTab
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        switch tab.tile {
        case .appIcon:
            AppIconView(size: size + 2)
                .frame(width: size, height: size)
        case .neutral:
            shape
                .fill(LinearGradient(
                    colors: [Color(light: "FFFFFF", dark: "6A6A70"), Color(light: "E6E6E9", dark: "48484D")],
                    startPoint: .top,
                    endPoint: .bottom
                ))
                .overlay {
                    shape.strokeBorder(Color(lightOpacity: 0.10, darkOpacity: 0.10), lineWidth: 0.5)
                }
                .overlay {
                    SettingsCenteredSymbol(name: tab.icon, pointSize: size * 0.52, color: Color(light: "48484D", dark: "F2F2F7"))
                }
                .frame(width: size, height: size)
        case .gradient(let top, let bottom):
            gradientTile(top: top, bottom: bottom, shape: shape)
        case .orbitIcon:
            if let image = Self.orbitImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                    }
            } else {
                gradientTile(top: "5ED8EE", bottom: "14A3C7", shape: shape)
            }
        }
    }

    private static let orbitImage = OrbitResources.iconImage()

    private func gradientTile(top: String, bottom: String, shape: RoundedRectangle) -> some View {
        shape
            .fill(LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom))
            .overlay {
                shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
            }
            .overlay {
                SettingsCenteredSymbol(name: tab.icon, pointSize: size * 0.52, color: .white)
            }
            .frame(width: size, height: size)
    }
}
