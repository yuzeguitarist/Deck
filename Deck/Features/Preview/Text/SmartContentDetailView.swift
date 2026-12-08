// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit

struct SmartContentDetailView: View {
    let analysis: SmartTextService.DetectionResult
    let text: String
    var edgeToEdgeCode: Bool = false
    var floatingCodeHeader: Bool = false
    var standaloneCodeHeight: CGFloat? = nil
    
    @State private var showCopied = false
    @State private var isCodeCopied = false
    @State private var codeCopyResetTask: Task<Void, Never>?
    
    var body: some View {
        VStack(alignment: .leading, spacing: Const.space12) {
            if let language = analysis.codeLanguage {
                codeSection(language: language)
            }

            if let jwt = analysis.jwt {
                jwtSection(jwt)
            }
            
            if !analysis.emails.isEmpty {
                detectedSection(
                    title: "邮箱地址",
                    icon: "envelope.fill",
                    items: analysis.emails,
                    color: .blue
                )
            }
            
            if !analysis.phones.isEmpty {
                detectedSection(
                    title: "电话号码",
                    icon: "phone.fill",
                    items: analysis.phones,
                    color: .green
                )
            }
            
            if !analysis.urls.isEmpty && analysis.codeLanguage == nil {
                VStack(alignment: .leading, spacing: Const.space4) {
                    Label("链接", systemImage: "link")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    
                    ForEach(analysis.urls.prefix(5), id: \.absoluteString) { url in
                        Link(destination: url) {
                            Text(url.absoluteString)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    
                    if analysis.urls.count > 5 {
                        Text("还有 \(analysis.urls.count - 5) 个链接...")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            
            if !analysis.ipAddresses.isEmpty {
                detectedSection(
                    title: "IP 地址",
                    icon: "network",
                    items: analysis.ipAddresses,
                    color: .purple
                )
            }
        }
        .overlay(alignment: .topTrailing) {
            if showCopied {
                Text("已复制")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.green)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showCopied)
    }
    
    private var codeViewportHeight: CGFloat {
        standaloneCodeHeight ?? (edgeToEdgeCode ? 246 : 220)
    }

    private var floatingCodeHeaderHeight: CGFloat {
        32
    }

    private var floatingCodeBlurHeight: CGFloat {
        52
    }

    private var floatingCodeTopInset: CGFloat {
        floatingCodeHeaderHeight + 10
    }

    private func codeHeader(language: SmartTextService.CodeLanguage) -> some View {
        HStack {
            Image(systemName: language.icon)
                .foregroundStyle(.purple)
            Text(language.rawValue)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.purple)

            Spacer()

            Button {
                handleCodeCopy()
            } label: {
                Image(systemName: isCodeCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }
    
    private func codeSection(language: SmartTextService.CodeLanguage) -> some View {
        Group {
            if floatingCodeHeader {
                ZStack(alignment: .top) {
                    CodeTextView(
                        text: text,
                        language: language,
                        topInset: floatingCodeTopInset
                    )
                    .frame(height: codeViewportHeight)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.18))
 
                    CodeHeaderBlurOverlay()
                        .frame(maxWidth: .infinity)
                        .frame(height: floatingCodeBlurHeight)
                        .allowsHitTesting(false)
 
                    codeHeader(language: language)
                        .padding(.horizontal, Const.space12)
                        .padding(.top, 9)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .clipShape(RoundedRectangle(cornerRadius: edgeToEdgeCode ? 0 : 6))
            } else {
                VStack(alignment: .leading, spacing: edgeToEdgeCode ? Const.space6 : Const.space8) {
                    codeHeader(language: language)
                        .padding(.top, edgeToEdgeCode ? Const.space8 : 0)
                        .padding(.horizontal, edgeToEdgeCode ? Const.space12 : 0)
                    
                    // Syntax highlighted code (TextKit, non-truncated)
                    CodeTextView(text: text, language: language)
                        .frame(height: codeViewportHeight)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
                        .clipShape(RoundedRectangle(cornerRadius: edgeToEdgeCode ? 0 : 6))
                }
            }
        }
    }
    
    private func detectedSection(title: String, icon: String, items: [String], color: Color) -> some View {
        VStack(alignment: .leading, spacing: Const.space4) {
            Label(LocalizedStringKey(title), systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            
            ForEach(Array(items.prefix(5).enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                    
                    Spacer()
                    
                    Button {
                        copyToClipboard(item)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 9))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            
            if items.count > 5 {
                Text("还有 \(items.count - 5) 项...")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func jwtSection(_ jwt: SmartTextService.JWTInfo) -> some View {
        VStack(alignment: .leading, spacing: Const.space8) {
            Label("JWT", systemImage: "key.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.orange)

            jwtBlock(title: "Header", text: jwt.header)
            jwtBlock(title: "Payload", text: jwt.payload)
        }
    }

    private func jwtBlock(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: Const.space4) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    copyToClipboard(text)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 9))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding(Const.space6)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
    
    private func handleCodeCopy() {
        copyToClipboard(text, showToast: false)
        withAnimation(.easeInOut(duration: 0.18)) {
            isCodeCopied = true
        }

        codeCopyResetTask?.cancel()
        codeCopyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isCodeCopied = false
                }
            }
        }
    }

    private func copyToClipboard(_ text: String, showToast: Bool = true) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)

        guard showToast else { return }
        showCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            showCopied = false
        }
    }
}

private struct CodeHeaderBlurOverlay: View {
    var body: some View {
        ZStack {
            WithinWindowBlurView(material: .headerView)

            LinearGradient(
                stops: [
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.10), location: 0.0),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.05), location: 0.42),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.02), location: 0.72),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black, location: 0.52),
                    .init(color: .black.opacity(0.40), location: 0.78),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

#Preview {
    VStack {
        SmartContentBadge(analysis: SmartTextService.DetectionResult(
            emails: ["test@example.com"],
            urls: [],
            phones: ["13800138000"],
            codeLanguage: .swift,
            ipAddresses: [],
            hashtags: [],
            mentions: [],
            jwt: nil
        ))
        
        SmartContentDetailView(
            analysis: SmartTextService.DetectionResult(
                emails: ["test@example.com", "hello@world.com"],
                urls: [URL(string: "https://apple.com")!],
                phones: ["13800138000"],
                codeLanguage: .swift,
                ipAddresses: ["192.168.1.1"],
                hashtags: [],
                mentions: [],
                jwt: nil
            ),
            text: "let x = 10\nprint(x)"
        )
    }
    .padding()
}
