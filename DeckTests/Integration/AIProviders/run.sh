#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/deck-ai-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cd "$project_root"
swiftc -swift-version 5 -parse-as-library \
    Deck/Core/AI/AIModelCatalog.swift Deck/Core/AI/AIPlanUsage.swift \
    Deck/Features/AI/Accounts/AIModelCatalogCache.swift Deck/Features/AI/Accounts/AIModelChoice.swift \
    Deck/Features/AI/Accounts/AIProviderConfiguration.swift Deck/Features/AI/Accounts/AIProviderType.swift \
    Deck/Features/AI/Conversations/AIJSONValue.swift Deck/Features/AI/Conversations/AIMessage.swift \
    Deck/Features/AI/Conversations/AIMessageAttachment.swift Deck/Features/AI/Conversations/AITokenEstimator.swift \
    Deck/Features/AI/Conversations/AIToolCall.swift Deck/Features/AI/Conversations/AIToolDefinition.swift \
    Deck/Features/AI/Providers/AIProviderProtocol.swift \
    Deck/Features/AI/Providers/AIModelDiscovery.swift \
    Deck/Features/AI/Providers/AnthropicProvider.swift \
    Deck/Features/AI/Providers/ChatGPTProvider.swift \
    Deck/Features/AI/Providers/ChatGPTProvider+ResponsesInput.swift \
    Deck/Features/AI/Providers/ChatGPTProvider+Streaming.swift \
    Deck/Features/AI/Providers/OpenAIAPIProvider.swift \
    Deck/Features/AI/Providers/OllamaProvider.swift \
    DeckTests/Integration/AIProviders/TestSupport.swift DeckTests/Integration/AIProviders/RegressionTests.swift \
    -o "$test_dir/ai-provider-tests"
"$test_dir/ai-provider-tests"
