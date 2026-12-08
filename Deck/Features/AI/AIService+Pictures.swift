// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// What a model gets of the pictures in a chat: the pictures themselves when it can see them, and
// otherwise the text in them.

import Foundation

extension AIService {
    /// Services that keep nothing are sent every picture again with each message. Of many, only the
    /// newest are worth that.
    private static let pictureLimit = 20

    /// The chat as it is sent to `provider`, and the chat with what was found out about its pictures.
    func showingPictures(of conversation: AIConversation, to provider: AIProviderProtocol) async -> (sent: AIConversation, kept: AIConversation) {
        let start = provider.managesOwnContext ? 0 : conversation.latestCompactBoundary?.summarizedMessageCount ?? 0
        let places = conversation.messages.indices.dropFirst(start).flatMap { message in
            conversation.messages[message].content.attachments.enumerated().filter { $0.element.picture != nil }.map { (message: message, attachment: $0.offset) }
        }
        guard !places.isEmpty else { return (conversation, conversation) }
        let sees = AIModelLimits.seesPictures(provider.providerType, model: provider.currentModel)
        let shown = places.suffix(Self.pictureLimit)
        var (sent, kept) = (conversation, conversation)
        for place in places {
            var attachment = conversation.messages[place.message].content.attachments[place.attachment]
            guard let picture = attachment.picture else { continue }
            // An agent has seen the earlier ones. They stay part of the messages it compares, without being read.
            if sees, provider.managesOwnContext, !shown.contains(where: { $0 == place }) { continue }
            let data = if let data = picture.data { data } else { await conversationStore.data(of: picture, in: conversation.id) }
            if sees, let data, shown.contains(where: { $0 == place }) {
                attachment.picture?.data = data
            } else {
                if attachment.ocrText == nil, let data {
                    let text = await AIMessageAttachment.text(in: data)
                    (attachment.ocrText, attachment.fullContent) = (text, text)
                    kept.messages[place.message].content.attachments[place.attachment] = attachment
                }
                attachment.picture = nil
            }
            sent.messages[place.message].content.attachments[place.attachment] = attachment
        }
        return (sent, kept)
    }

    /// Whether `error` says that the model was sent a picture and cannot see. It is then sent none any more.
    func learnsBlindness(from error: Error, in conversation: AIConversation, of provider: AIProviderProtocol) -> Bool {
        let (type, model) = (provider.providerType, provider.currentModel)
        let isRefusal = if case AgentSessionError.cannotSee = error { true } else { (error as? AIProviderError)?.isAboutPictures ?? false }
        guard isRefusal, AIModelLimits.seesPictures(type, model: model),
              conversation.messages.contains(where: { $0.content.attachments.contains { $0.picture != nil } }) else { return false }
        AIModelLimits.learnBlindness(of: type, model: model)
        return true
    }
}
