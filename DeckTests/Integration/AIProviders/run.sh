#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/deck-ai-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cd "$project_root"
swiftc -swift-version 5 -parse-as-library \
    Deck/Core/AI/AIContextBudget.swift Deck/Core/AI/AIHTTPRedirectDelegate.swift Deck/Core/AI/AIModelCatalog.swift Deck/Core/AI/AIPlanUsage.swift \
    Deck/Core/AI/AITokenEstimator.swift Deck/Core/AI/AIToolHistoryTrimmer.swift \
    Deck/Features/AI/Accounts/AIModelCatalogCache.swift Deck/Features/AI/Accounts/AIModelChoice.swift \
    Deck/Features/AI/Accounts/AIProviderConfiguration.swift Deck/Features/AI/Accounts/AIProviderType.swift \
    Deck/Features/AI/Conversations/AIChatTranscript.swift Deck/Features/AI/Conversations/AICompactService.swift \
    Deck/Features/AI/Conversations/AIConversation.swift Deck/Features/AI/Conversations/AIConversationSummary.swift \
    Deck/Features/AI/Conversations/AIConversationStore.swift \
    Deck/Features/AI/Conversations/AIJSONValue.swift Deck/Features/AI/Conversations/AIMessage.swift \
    Deck/Features/AI/Conversations/AIMessageAttachment.swift Deck/Features/AI/Conversations/AIPicture.swift \
    Deck/Features/AI/Conversations/AITokenEstimator+Messages.swift \
    Deck/Features/AI/Conversations/AIToolCall.swift Deck/Features/AI/Conversations/AIToolDefinition.swift \
    Deck/Features/AI/Providers/AIProviderProtocol.swift Deck/Features/AI/Providers/AIModelLimits.swift \
    Deck/Features/AI/Providers/AIModelDiscovery.swift \
    Deck/Features/AI/Providers/AnthropicProvider.swift \
    Deck/Features/AI/Providers/ChatGPTProvider.swift \
    Deck/Features/AI/Providers/ChatGPTProvider+ResponsesInput.swift \
    Deck/Features/AI/Providers/ChatGPTProvider+Streaming.swift \
    Deck/Features/AI/Providers/OpenAIAPIProvider.swift \
    Deck/Features/AI/Providers/OllamaProvider.swift \
    Deck/Features/AI/Tools/AIToolExecutionResult.swift Deck/Features/AI/Tools/AIToolResultText.swift Deck/Features/AI/Tools/AIToolRound.swift Deck/Features/AI/Providers/AIConnection.swift \
    DeckTests/Integration/AIProviders/TestSupport.swift DeckTests/Integration/AIProviders/ContextTests.swift \
    DeckTests/Integration/AIProviders/ConversationTests.swift \
    DeckTests/Integration/AIProviders/PictureTests.swift DeckTests/Integration/AIProviders/RegressionTests.swift \
    -o "$test_dir/ai-provider-tests"
mkdir "$test_dir/home"
HOME="$test_dir/home" CFFIXED_USER_HOME="$test_dir/home" "$test_dir/ai-provider-tests"
