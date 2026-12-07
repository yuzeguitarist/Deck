// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct SmartContentBadge: View {
    let analysis: SmartTextService.DetectionResult
    var isMarkdown: Bool = false
    var calculationResult: SmartTextService.CalculationResult? = nil

    var body: some View {
        HStack(spacing: 4) {
            // Computed result is shown first.
            if let calc = calculationResult {
                CalculationBadge(result: calc)
            }

            if isMarkdown {
                Badge(icon: "doc.richtext", text: "MD", color: .indigo)
            }

            if analysis.jwt != nil {
                Badge(icon: "key.fill", text: "JWT", color: .orange)
            }

            if let language = analysis.codeLanguage {
                Badge(icon: language.icon, text: language.rawValue, color: .purple)
            }

            if !analysis.emails.isEmpty {
                Badge(icon: "envelope", text: "\(analysis.emails.count)", color: .blue)
            }

            if !analysis.phones.isEmpty {
                Badge(icon: "phone", text: "\(analysis.phones.count)", color: .green)
            }

            if !analysis.urls.isEmpty && analysis.codeLanguage == nil {
                Badge(icon: "link", text: "\(analysis.urls.count)", color: .orange)
            }
        }
    }

    private struct Badge: View {
        let icon: String
        let text: String
        let color: Color

        var body: some View {
            HStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 8))
                if text != "1" {
                    Text(text)
                        .font(.system(size: 9, weight: .medium))
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(color.opacity(0.15))
            .foregroundStyle(color)
            .clipShape(Capsule())
        }
    }

    private struct CalculationBadge: View {
        let result: SmartTextService.CalculationResult

        var body: some View {
            HStack(spacing: 3) {
                Image(systemName: "equal")
                    .font(.system(size: 8, weight: .bold))
                Text(result.formattedResult)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.cyan.opacity(0.15))
            .foregroundStyle(.cyan)
            .clipShape(Capsule())
        }
    }
}
