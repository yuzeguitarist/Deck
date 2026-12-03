// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI.h>

using namespace metal;

[[ stitchable ]] half4 deckSidebarProgressiveBlur(
    float2 position,
    SwiftUI::Layer layer,
    float contentTop,
    float fullBlurY,
    float clearY,
    float2 axis
) {
    const float radius = 16.0 * (1.0 - smoothstep(fullBlurY, clearY, contentTop + position.y));
    if (radius < 0.01) {
        return layer.sample(position);
    }

    float4 color = float4(0.0);
    float totalWeight = 0.0;
    for (int index = -32; index <= 32; ++index) {
        const float distance = float(index) / 32.0;
        const float weight = exp(-4.5 * distance * distance);
        color += float4(layer.sample(position + axis * radius * distance)) * weight;
        totalWeight += weight;
    }
    return half4(color / totalWeight);
}
