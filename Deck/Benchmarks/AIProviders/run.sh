#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/deck-ai-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cd "$project_root"
swiftc -swift-version 5 -parse-as-library \
    Models/AIProvider.swift Models/AIMessage.swift Core/AI/AIModelCatalog.swift Core/AI/AIPlanUsage.swift Services/AI/AITokenEstimator.swift \
    Services/AI/AIProviders/AIProviderProtocol.swift \
    Services/AI/AIProviders/AIModelDiscovery.swift \
    Services/AI/AIProviders/AnthropicProvider.swift \
    Services/AI/AIProviders/ChatGPTProvider.swift \
    Services/AI/AIProviders/OpenAIAPIProvider.swift \
    Services/AI/AIProviders/OllamaProvider.swift \
    Benchmarks/AIProviders/TestSupport.swift Benchmarks/AIProviders/RegressionTests.swift \
    -o "$test_dir/ai-provider-tests"
"$test_dir/ai-provider-tests"
