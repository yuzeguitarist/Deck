#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/deck-agent-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cd "$project_root"
swiftc -swift-version 5 -parse-as-library \
    Deck/Core/AI/AIModelCatalog.swift Deck/Core/AI/AIPlanUsage.swift \
    Deck/Features/AI/Accounts/AIProvider.swift Deck/Features/AI/Conversations/AIMessage.swift \
    Deck/Core/AI/Agents/AgentEvent.swift Deck/Core/AI/Agents/AgentLineBuffer.swift \
    Deck/Core/AI/Agents/ClaudeCodeProtocol.swift Deck/Core/AI/Agents/ACP.swift \
    Deck/Features/AI/Agents/AgentCLITool.swift Deck/Features/AI/Agents/AgentCLI.swift Deck/Features/AI/Agents/AgentProcess.swift \
    Deck/Features/AI/Agents/AgentLaunch.swift Deck/Features/AI/Agents/AgentSession.swift Deck/Features/AI/Agents/AgentSessionError.swift \
    Deck/Features/AI/Agents/AgentTurnQueue.swift Deck/Features/AI/Agents/ClaudeCodeSession.swift \
    Deck/Features/AI/Agents/ACPSession.swift Deck/Features/AI/Agents/ACPAgent.swift Deck/Features/AI/Agents/CursorWorkspace.swift \
    DeckTests/Integration/AIProviders/TestSupport.swift \
    DeckTests/Integration/Agents/StandInAgents.swift DeckTests/Integration/Agents/SessionTests.swift \
    -o "$test_dir/agent-session-tests"
"$test_dir/agent-session-tests"
