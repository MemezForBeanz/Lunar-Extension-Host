/* The glass shaders (lunar_glass_d3d11.inc draws with them), compiled at build time by
   compile_shaders.cpp. */
const char *GLASS_HLSL = R"(
cbuffer D : register(b0) {
    float4 src_info;      /* 1/src size, last valid src px */
    float4 dst_info;      /* dest level size w h, dest->src scale, level shift factor (1 << shift) */
    float4 regions[16];   /* level-0 px x0 y0 x1 y1 */
};
struct VO { float4 pos : SV_POSITION; };
/* six vertices per region: one draw covers them all. Bounds round outward in the
   destination level (floor(min / s), ceil(max / s)): a region ending mid-texel (the window's
   right or bottom edge) still writes its last texel, which the reads below clamp to. */
VO vs_regions(uint id : SV_VertexID) {
    float4 r = regions[id / 6] / dst_info.w;
    r.xy = floor(r.xy); r.zw = ceil(r.zw);
    uint k = id % 6;
    float2 c = float2((k == 1 || k == 2 || k == 4) ? r.z : r.x, (k == 2 || k == 4 || k == 5) ? r.w : r.y);
    VO o; o.pos = float4(c / dst_info.xy * float2(2, -2) + float2(-1, 1), 0, 1); return o;
}
Texture2D src : register(t0);
SamplerState smp : register(s1);
float4 tap(float2 p) { return src.SampleLevel(smp, clamp(p, 0.5, src_info.zw) * src_info.xy, 0); }
/* full -> 1/4: the 4x4 block, four bilinear taps */
float4 ps_down4(VO i) : SV_Target {
    float2 p = i.pos.xy * 4;
    return (tap(p + float2(-1, -1)) + tap(p + float2(1, -1)) + tap(p + float2(-1, 1)) + tap(p + float2(1, 1))) * 0.25;
}
float4 ps_down(VO i) : SV_Target {
    float2 p = i.pos.xy * 2;
    return (tap(p) * 4 + tap(p + float2(-1, -1)) + tap(p + float2(1, -1)) + tap(p + float2(-1, 1)) + tap(p + float2(1, 1))) / 8;
}
float4 ps_up(VO i) : SV_Target {
    float2 p = i.pos.xy * 0.5;
    float4 s = tap(p + float2(-1, 0)) + tap(p + float2(1, 0)) + tap(p + float2(0, -1)) + tap(p + float2(0, 1));
    s += 2 * (tap(p + float2(-0.5, -0.5)) + tap(p + float2(0.5, -0.5)) + tap(p + float2(-0.5, 0.5)) + tap(p + float2(0.5, 0.5)));
    return s / 12;
}

cbuffer G : register(b0) {
    float4 rect;    /* x1 y1 x2 y2, main-client px */
    float4 frame;   /* origin x y; px -> uv scale x y */
    float4 shape;   /* valid w h of the sample (px), corner radius, lens falloff (px in from the rim) */
    float4 optic;   /* displacement at the rim px, hover lift, opacity, hollow depth (0: none) */
    float4 tint;    /* rgb; a: the tint's share over what is under it */
    float4 rim;     /* rgb; a: the specular lobe's peak alpha */
    float4 inner;   /* rgb; a: the inner shade's alpha */
    float4 well;    /* the opaque well's rgb; a: px over which the glass eases into it (0: none) */
    float4 extra;   /* chromatic split px per channel, lobe floor alpha, blur share at the rim (<0: sharp rim), 0 */
    float4 light;   /* toward the light xy; luminance at most z, at least w (1, 0: unbounded) */
    float4 more;    /* px in from the rim where it is all blur; 1: no valid copy this frame (the tint alone);
                       the last written blur texel's centre x y (px) */
};
Texture2D sharp : register(t1); Texture2D blurred : register(t2);
struct PI { float4 pos : SV_POSITION; float4 col : COLOR0; float2 uv : TEXCOORD0; };
float3 at(Texture2D t, float2 p) { return t.SampleLevel(smp, clamp(p, 0.5, shape.xy - 0.5) * frame.zw, 0).rgb; }
/* the blur is at 1/4: its reads stop at the centre of the last texel the chain wrote */
float3 at_blur(float2 p) { return blurred.SampleLevel(smp, clamp(p, 0.5, more.zw) * frame.zw, 0).rgb; }
float3 to_lin(float3 c) { return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }
float3 to_srgb(float3 c) { return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055; }
/* the lit result's luminance at most light.z, at least light.w (labels keep their contrast) */
float3 bound_lum(float3 col) {
    float3 lin = to_lin(saturate(col));
    float y = dot(lin, float3(0.2126, 0.7152, 0.0722));
    if (y > light.z) lin *= light.z / y;
    y = dot(lin, float3(0.2126, 0.7152, 0.0722));
    /* raised to the floor keeping its hue: scaled toward the gamut's edge first, and
       only the rest of the way by mixing in white */
    if (y < light.w) {
        lin *= min(light.w / max(y, 1e-4), 1 / max(max(lin.r, max(lin.g, lin.b)), 1e-4));
        y = dot(lin, float3(0.2126, 0.7152, 0.0722));
        if (y < light.w) lin += (1 - lin) * ((light.w - y) / max(1e-4, 1 - y));
    }
    return to_srgb(lin);
}
float4 ps_glass(PI i) : SV_Target {
    float2 p = i.pos.xy + frame.xy;
    float2 c = (rect.xy + rect.zw) * 0.5, hs = (rect.zw - rect.xy) * 0.5;
    float r = min(shape.z, min(hs.x, hs.y));
    float2 d = p - c;
    float2 q = abs(d) - (hs - r);
    float sd = length(max(q, 0)) + min(max(q.x, q.y), 0) - r;
    /* coverage over a 1.25 px band centred on the edge (a 1 px step read as stairs on
       the larger radii); the quad reaches 1 px past the rect, so the band fits */
    float cov = saturate(0.5 - sd * 0.8) * optic.z;         /* the quad's own colour is transparent */
    if (cov <= 0) discard;
    float depth = max(0, -sd);
    /* the body of a surface with no well (the veil, chrome, the transport): past the lens band it is
       the scene as it is, tinted and bounded; no lens, normal, lobe or shade work there */
    [branch] if (optic.w <= 0 && well.a <= 0 && more.y < 0.5 && depth > shape.w + 2) {
        float3 b = lerp(at_blur(p), tint.rgb, tint.a);
        float b_hi = max(b.r, max(b.g, b.b)), b_lo = saturate(min(b.r, min(b.g, b.b)));
        [branch] if ((light.z < 1 && b_hi * b_hi > light.z) || (light.w > 0 && b_lo * b_lo * sqrt(b_lo) < light.w))
            b = bound_lum(b);
        return float4(b, cov);
    }
    /* under the opaque well nothing shows; the well's own anti-aliased edge (ImGui's 1 px
       fringe, half of it outside) lies over glass that already has the well's colour */
    if (optic.w > 0 && depth > optic.w + 1.5) discard;
    float2 sg = float2(d.x < 0 ? -1 : 1, d.y < 0 ? -1 : 1);
    float2 m = max(q, 0);
    float2 gr = (m.x + m.y > 0) ? normalize(m) : (q.x > q.y ? float2(1, 0) : float2(0, 1));
    float2 n = sg * gr;                                     /* outward normal */
    float u = 1 - saturate(depth / max(1, shape.w));        /* 1 at the rim, 0 past the falloff */
    float lens = optic.x * (1 - sqrt(saturate(1 - u * u))); /* ~0 inside, rising to the rim */
    float2 sp = p - n * lens;                               /* refracted inward */
    /* text-heavy edges: mostly blurred even at the rim, fully 3 px in (no legible glyph
       fragments); chrome over the floor: sharper toward the rim. Where it is all blur
       (the body), the sharp and split samples are skipped. */
    float k = extra.z >= 0 ? lerp(extra.z, 1, saturate(depth / more.x)) : smoothstep(0, 1, 1 - u);
    float3 col = tint.rgb;                                  /* no valid copy this frame: the tint */
    [branch] if (more.y < 0.5) {
        col = at_blur(sp);
        [branch] if (k < 0.999) {
            float3 s = at(sharp, sp);
            [branch] if (extra.x > 0) { float ca = extra.x * u; s.r = at(sharp, sp - n * ca).r; s.b = at(sharp, sp + n * ca).b; }
            col = lerp(s, col, k);
        }
        col = lerp(col, tint.rgb, tint.a);
        float inside = (p.x >= 0 && p.y >= 0 && p.x < shape.x && p.y < shape.y) ? 1 : 0;
        col = lerp(tint.rgb, col, inside);                  /* past the window: the tint */
    }
    /* one specular lobe on a 1.2 px rim, brightest facing the light, the floor elsewhere,
       and a faint shade inside the far side */
    float f = dot(n, light.xy);
    /* inside the coverage band only (no notches where an arc's edge is part-covered) */
    float line_ = saturate(1.7 - depth) * smoothstep(0, 1.25, depth + 0.5);
    float a = lerp(extra.y, saturate(rim.a + 0.10 * optic.y), pow(saturate(f), 2));
    col = lerp(col, rim.rgb, line_ * a);
    col = lerp(col, inner.rgb, saturate(inner.a * saturate(-f) * exp(-depth / 2.5)));
    /* labels on it keep their contrast: the lit result is bounded, lobe and shade included */
    /* skipped where the pixel is provably inside the bounds (the veil's body over a night
       sky): lum <= to_lin(max) <= max^2, lum >= to_lin(min) >= min^2.5 */
    float c_hi = max(col.r, max(col.g, col.b)), c_lo = saturate(min(col.r, min(col.g, col.b)));
    bool bounded = (light.z >= 1 || c_hi * c_hi <= light.z) && (light.w <= 0 || c_lo * c_lo * sqrt(c_lo) >= light.w);
    [branch] if (!bounded) col = bound_lum(col);
    /* one continuous ease into the opaque well, which Lua draws from the hollow depth in */
    [branch] if (well.a > 0) col = lerp(col, well.rgb, smoothstep(optic.w - well.a, optic.w, depth));
    return float4(col, cov);
}

/* A rounded image (posters, artwork) through ImGui's own texture and sampler: a square
   quad 1 px past the rect, its alpha the rounded rect's analytic coverage over the same
   1.25 px band as the glass (ImGui's polygon arcs stepped on small radii). */
cbuffer M : register(b0) {
    float4 mrect;   /* x1 y1 x2 y2 (ImGui px) */
    float4 mshape;  /* origin x y, corner radius, 0 */
};
Texture2D img : register(t0); SamplerState img_smp : register(s0);
float4 ps_mask(PI i) : SV_Target {
    float2 p = i.pos.xy + mshape.xy;
    float2 c = (mrect.xy + mrect.zw) * 0.5, hs = (mrect.zw - mrect.xy) * 0.5;
    float r = min(mshape.z, min(hs.x, hs.y));
    float2 q = abs(p - c) - (hs - r);
    float sd = length(max(q, 0)) + min(max(q.x, q.y), 0) - r;
    float cov = saturate(0.5 - sd * 0.8);
    if (cov <= 0) discard;
    float4 t = img.Sample(img_smp, saturate(i.uv)) * i.col;
    return float4(t.rgb, t.a * cov);
}
)";
