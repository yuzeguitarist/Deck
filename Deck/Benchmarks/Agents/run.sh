#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/deck-agent-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cd "$project_root"
swiftc -swift-version 5 -parse-as-library \
    Models/AIProvider.swift Models/AIMessage.swift Core/AI/AIModelCatalog.swift Core/AI/AIPlanUsage.swift \
    Core/AI/Agents/AgentEvent.swift Core/AI/Agents/AgentLines.swift \
    Core/AI/Agents/ClaudeCodeProtocol.swift Core/AI/Agents/ACPProtocol.swift \
    Services/AI/Agents/AgentCLITool.swift Services/AI/Agents/AgentCLI.swift Services/AI/Agents/AgentProcess.swift \
    Services/AI/Agents/AgentLaunch.swift Services/AI/Agents/AgentSession.swift Services/AI/Agents/AgentSessionError.swift \
    Services/AI/Agents/AgentTurnQueue.swift Services/AI/Agents/ClaudeCodeSession.swift \
    Services/AI/Agents/ACPSession.swift Services/AI/Agents/ACPAgent.swift Services/AI/Agents/CursorWorkspace.swift \
    Benchmarks/AIProviders/TestSupport.swift \
    Benchmarks/Agents/StandInAgents.swift Benchmarks/Agents/SessionTests.swift \
    -o "$test_dir/agent-session-tests"
"$test_dir/agent-session-tests"
