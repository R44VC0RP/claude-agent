#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// A soft band of the accent color that travels along a limit bar, track and fill, while its account serves requests.
[[ stitchable ]] half4 sweep(float2 position, half4 color, float2 size, float time, half4 accent) {
    if (color.a == 0.0h) return color;
    float travel = size.x + 90.0;
    float center = fmod(time * 110.0, travel) - 45.0;
    float band = smoothstep(45.0, 0.0, abs(position.x - center));
    half3 base = color.rgb / max(color.a, 0.001h);
    half3 lit = mix(base, accent.rgb, half(band));
    half alpha = max(color.a, half(band) * 0.9h);
    return half4(lit * alpha, alpha);
}
