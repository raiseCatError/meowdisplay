#!/bin/bash
# Run via t7run bash <mission-worktree>/.engineering/2.3/tools/adaptive-session7.sh <source-worktree>
set -euo pipefail
: "${T7_RUN_DIR:?run with t7run}"
driver="$(cd "$(dirname "$0")" && pwd)/adaptive-session7.swift"
cd "${1:?provide the product source worktree}"
export DEVELOPER_DIR=/Volumes/XcodeBuilds/Xcode/Xcode-27.1.app/Contents/Developer
# These app declarations live in large unrelated translation units. Extract them verbatim.
{
    echo "import Foundation"
    sed -n '/^enum StreamQuality:/,/^}/p' Mac/MacSender.swift
    sed -n '/^enum TransportChannel:/,/^}/p; /^enum QUICFrameLimits {/,/^}/p' Shared/QUICTransportProtocol.swift
    sed -n '/^enum WireMessage {/,/^}/p' Shared/Protocol.swift
} > "$TMPDIR/AppDeclarations.swift"
sources=(Shared/{AdaptiveStreamingController,AdaptiveStreamingModel,AdaptiveStreamingWiring,RefreshNegotiation,NetworkCost,StreamingProfile,StreamingMode,StreamingPriority,DecodeCeiling,ConnectionRoute,PeerNumber,CodecCapability,EncoderCapability}.swift
         Shared/StreamDiagnostics{Core,Colour,Classifier,Resources,Metrics,Wire}.swift
         Mac/{AdaptiveStreamingSession,MacSenderPipelineState,TransportSafety,LogPolicies}.swift MacTests/AdaptiveStreamingSimulation.swift)
xcrun --sdk macosx swiftc -j 2 -swift-version 6 -target arm64-apple-macos14.0 \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" "$TMPDIR/AppDeclarations.swift" "${sources[@]}" "$driver" -o "$TMPDIR/trace-report"
"$TMPDIR/trace-report"
