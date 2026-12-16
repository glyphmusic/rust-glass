// Everything that is not glass: fills, strokes, shadows, text, icons, images.

struct Shape {
    rect: vec4f,
    uv: vec4f,          // texture coords, or gradient direction in xy
    color: vec4f,
    color2: vec4f,
    radius: vec2f,
    stroke: f32,
    soft: f32,
    clip: vec4f,
    kind: u32,
    mask: u32,
    power: f32,
    pad: f32,
};

@group(0) @binding(3) var<storage, read> shapes: array<Shape>;
@group(1) @binding(0) var glyphs: texture_2d<f32>;
@group(1) @binding(1) var sprites: texture_2d<f32>;
@group(2) @binding(0) var image: texture_2d<f32>;

const RRECT: u32 = 0u;
const GLYPH: u32 = 1u;
const SPRITE: u32 = 2u;
const IMAGE: u32 = 3u;
const ARC: u32 = 4u;
const LINE: u32 = 5u;
// The inside of glass drawn at half resolution: premultiplied, scaled up.
const HALF: u32 = 6u;

struct VOut {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    @location(1) t: vec2f,
    @location(2) @interpolate(flat) i: u32,
    @location(3) @interpolate(flat) img_lod: f32,
};

@vertex
fn vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> VOut {
    let s = shapes[ii];
    let c = quad_corner(vi);
    var lo0 = s.rect.xy;
    var hi0 = s.rect.zw;
    if (s.kind == LINE) {
        let r = s.stroke + 1.0;
        lo0 = min(s.rect.xy, s.rect.zw) - r;
        hi0 = max(s.rect.xy, s.rect.zw) + r;
    } else if (s.kind == RRECT || s.kind == ARC) {
        let e = s.soft * 2.5 + 1.0;
        lo0 -= e;
        hi0 += e;
    }
    let lo = max(lo0, floor(s.clip.xy));
    let hi = min(hi0, ceil(s.clip.zw));
    var o: VOut;
    if (lo.x >= hi.x || lo.y >= hi.y) {
        o.p = vec2f(0.0);
        o.t = vec2f(0.0);
        o.pos = vec4f(-2.0, -2.0, 0.0, 1.0);
        o.i = ii;
        o.img_lod = 0.0;
        return o;
    }
    o.p = mix(lo, hi, c);
    let u = (o.p - lo0) / max(hi0 - lo0, vec2f(1e-5));
    o.t = mix(s.uv.xy, s.uv.zw, u);
    o.pos = to_ndc(o.p);
    o.i = ii;
    var lod = 0.0;
    if (s.kind == IMAGE) {
        let texels = abs(s.uv.zw - s.uv.xy) * vec2f(textureDimensions(image));
        let ratio = texels / max(s.rect.zw - s.rect.xy, vec2f(1.0));
        lod = max(log2(max(max(ratio.x, ratio.y), 0.001)), 0.0);
        if (lod < 0.08) {
            lod = 0.0;
        }
    }
    o.img_lod = lod;
    return o;
}

@fragment
fn fs(in: VOut) -> @location(0) vec4f {
    let s = shapes[in.i];
    let p = in.p;
    var cov = 1.0;
    var color = s.color;
    let center = (s.rect.xy + s.rect.zw) * 0.5;
    let half = (s.rect.zw - s.rect.xy) * 0.5;

    if (s.kind == HALF) {
        let c = textureSampleLevel(image, samp, in.t, 0.0).rgb;
        let a = s.color.a * clip_coverage(s.clip, p) * mask_coverage(s.mask, p);
        return vec4f(c * a, a);
    }
    if (s.kind == GLYPH) {
        if (s.soft > 0.0) {
            // Nine vertical tent taps. Samples outside the original glyph
            // are transparent so adjacent atlas entries cannot bleed in.
            let h = max(s.rect.w - s.rect.y - 2.0 * s.soft, 0.001);
            let y = p.y - s.rect.y - s.soft;
            cov = 0.0;
            for (var i = -4; i <= 4; i++) {
                let v = (y + f32(i) * s.soft * 0.25) / h;
                if (v >= 0.0 && v <= 1.0) {
                    let uv = vec2f(in.t.x, mix(s.uv.y, s.uv.w, v));
                    cov += textureSampleLevel(glyphs, samp, uv, 0.0).r * (5.0 - abs(f32(i))) / 25.0;
                }
            }
        } else {
            cov = textureSampleLevel(glyphs, samp, in.t, 0.0).r;
        }
    } else if (s.kind == SPRITE) {
        let t = textureSampleLevel(sprites, samp, in.t, 0.0);
        color = vec4f(t.rgb / max(t.a, 1e-4), t.a * s.color.a);
    } else if (s.kind == LINE) {
        let a = s.rect.xy;
        let ab = s.rect.zw - a;
        let h = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-5), 0.0, 1.0);
        let d = length(p - a - ab * h) - s.stroke;
        cov = edge_aa(d);
    } else if (s.kind == ARC) {
        // radius.x = start angle, radius.y = sweep, round caps
        let q = p - center;
        let rr = min(half.x, half.y) - s.stroke;
        var ang = atan2(q.y, q.x) - s.radius.x;
        ang = ang - floor(ang / 6.2831853) * 6.2831853;
        var d: f32;
        if (ang <= s.radius.y) {
            d = abs(length(q) - rr) - s.stroke;
        } else {
            let e0 = vec2f(cos(s.radius.x), sin(s.radius.x)) * rr;
            let e = s.radius.x + s.radius.y;
            let e1 = vec2f(cos(e), sin(e)) * rr;
            d = min(length(q - e0), length(q - e1)) - s.stroke;
        }
        cov = edge_aa(d);
        // The round cap before the start keeps the start color.
        var at = clamp(ang / max(s.radius.y, 1e-3), 0.0, 1.0);
        if (ang > s.radius.y && 6.2831853 - ang < ang - s.radius.y) {
            at = 0.0;
        }
        color = mix(s.color, s.color2, at);
    } else {
        let d = sd_squircle(p - center, half, s.radius, s.power).x;
        if (s.stroke > 0.0) {
            cov = edge_aa(abs(d + s.stroke * 0.5) - s.stroke * 0.5);
        } else if (s.soft > 0.0) {
            cov = 1.0 / (1.0 + exp(d / (s.soft * 0.42)));
        } else {
            cov = edge_aa(d);
        }
        if (s.kind == IMAGE) {
            let t = textureSampleLevel(image, samp, in.t, in.img_lod);
            color = vec4f(t.rgb * s.color.rgb, t.a * s.color.a);
        } else {
            let t = clamp(dot((p - s.rect.xy) / max(half * 2.0, vec2f(1.0)), s.uv.xy), 0.0, 1.0);
            color = mix(s.color, s.color2, t);
        }
    }

    let a = color.a * cov * clip_coverage(s.clip, p) * mask_coverage(s.mask, p);
    if (a <= 0.0) {
        discard;
    }
    return vec4f(color.rgb * a, a);
}

// Fast path for monochrome glyphs without motion blur (masked or unmasked).
struct GlyphOut {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    @location(1) uv: vec2f,
    @location(2) @interpolate(flat) color: vec4f,
    @location(3) @interpolate(flat) clip: vec4f,
    @location(4) @interpolate(flat) mask: u32,
};

@vertex
fn vs_glyph(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> GlyphOut {
    let s = shapes[ii];
    let c = quad_corner(vi);
    let lo0 = s.rect.xy;
    let hi0 = s.rect.zw;
    let lo = max(lo0, floor(s.clip.xy));
    let hi = min(hi0, ceil(s.clip.zw));
    if (lo.x >= hi.x || lo.y >= hi.y) {
        return GlyphOut(vec4f(-2.0, -2.0, 0.0, 1.0), vec2f(0.0), vec2f(0.0), vec4f(0.0), vec4f(0.0), 0u);
    }
    let p = mix(lo, hi, c);
    let u = (p - lo0) / max(hi0 - lo0, vec2f(1e-5));
    let uv = mix(s.uv.xy, s.uv.zw, u);
    return GlyphOut(to_ndc(p), p, uv, s.color, s.clip, s.mask);
}

@fragment
fn fs_glyph(in: GlyphOut) -> @location(0) vec4f {
    var a = in.color.a * textureSampleLevel(glyphs, samp, in.uv, 0.0).r * clip_coverage(in.clip, in.p);
    if (a <= 0.0) {
        discard;
    }
    if (in.mask != 0u) {
        a *= mask_coverage(in.mask, in.p);
        if (a <= 0.0) {
            discard;
        }
    }
    return vec4f(in.color.rgb * a, a);
}

// Fast path for solid/gradient filled rounded rectangles (cards, tracks,
// separators), both masked and unmasked. Zero texture fetches in fragment stage.
struct RRectOut {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    @location(1) @interpolate(flat) center_half: vec4f,
    @location(2) @interpolate(flat) rad_pow_grad: vec4f,
    @location(3) @interpolate(flat) color: vec4f,
    @location(4) @interpolate(flat) color2: vec4f,
    @location(5) @interpolate(flat) clip: vec4f,
    @location(6) @interpolate(flat) grad_xy: vec2f,
    @location(7) @interpolate(flat) mask: u32,
};

@vertex
fn vs_rrect(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> RRectOut {
    let s = shapes[ii];
    let c = quad_corner(vi);
    let lo0 = s.rect.xy - 1.0;
    let hi0 = s.rect.zw + 1.0;
    let lo = max(lo0, floor(s.clip.xy));
    let hi = min(hi0, ceil(s.clip.zw));
    let center = (s.rect.xy + s.rect.zw) * 0.5;
    let half = (s.rect.zw - s.rect.xy) * 0.5;
    if (lo.x >= hi.x || lo.y >= hi.y) {
        return RRectOut(vec4f(-2.0, -2.0, 0.0, 1.0), vec2f(0.0), vec4f(0.0), vec4f(0.0), vec4f(0.0), vec4f(0.0), vec4f(0.0), vec2f(0.0), 0u);
    }
    let p = mix(lo, hi, c);
    let has_grad = select(0.0, 1.0, s.uv.x != 0.0 || s.uv.y != 0.0);
    return RRectOut(
        to_ndc(p),
        p,
        vec4f(center, half),
        vec4f(s.radius, s.power, has_grad),
        s.color,
        s.color2,
        s.clip,
        s.uv.xy,
        s.mask,
    );
}

@fragment
fn fs_rrect(in: RRectOut) -> @location(0) vec4f {
    let center = in.center_half.xy;
    let half = in.center_half.zw;
    let d = sd_squircle(in.p - center, half, in.rad_pow_grad.xy, in.rad_pow_grad.z).x;
    let cov = edge_aa(d);
    if (cov <= 0.0) {
        discard;
    }
    var color = in.color;
    if (in.rad_pow_grad.w > 0.5) {
        let min_p = center - half;
        let t = clamp(dot((in.p - min_p) / max(half * 2.0, vec2f(1.0)), in.grad_xy), 0.0, 1.0);
        color = mix(in.color, in.color2, t);
    }
    var a = color.a * cov * clip_coverage(in.clip, in.p);
    if (a <= 0.0) {
        discard;
    }
    if (in.mask != 0u) {
        a *= mask_coverage(in.mask, in.p);
        if (a <= 0.0) {
            discard;
        }
    }
    return vec4f(color.rgb * a, a);
}

// Inscribed interior box of an unmasked opaque rounded rectangle, guaranteed
// to have edge_aa == 1.0 and clip_coverage == 1.0 on every pixel inside.
fn opaque_inscribed(s: Shape) -> vec4f {
    let half = (s.rect.zw - s.rect.xy) * 0.5;
    let r = min(s.radius, half);
    let in_lo = ceil(max(s.rect.xy + r + 1.0, s.clip.xy + 1.0));
    let in_hi = floor(min(s.rect.zw - r - 1.0, s.clip.zw - 1.0));
    return vec4f(in_lo, in_hi);
}

fn hollow_ring_pos(vi: u32, out_lo: vec2f, out_hi: vec2f, in_lo: vec2f, in_hi: vec2f) -> vec2f {
    let side = (vi >> 1u) & 3u;
    let inner = (vi & 1u) == 1u;
    var p: vec2f;
    if (side == 0u) {
        p = select(vec2f(out_lo.x, out_lo.y), vec2f(in_lo.x, in_lo.y), inner);
    } else if (side == 1u) {
        p = select(vec2f(out_hi.x, out_lo.y), vec2f(in_hi.x, in_lo.y), inner);
    } else if (side == 2u) {
        p = select(vec2f(out_hi.x, out_hi.y), vec2f(in_hi.x, in_hi.y), inner);
    } else {
        p = select(vec2f(out_lo.x, out_hi.y), vec2f(in_lo.x, in_hi.y), inner);
    }
    return p;
}

// 10-vertex hollow border of a large opaque rounded rectangle (reuses fs_rrect).
@vertex
fn vs_rrect_ring(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> RRectOut {
    let s = shapes[ii];
    let lo = max(s.rect.xy - 1.0, floor(s.clip.xy));
    let hi = min(s.rect.zw + 1.0, ceil(s.clip.zw));
    let ins = opaque_inscribed(s);
    let center = (s.rect.xy + s.rect.zw) * 0.5;
    let half = (s.rect.zw - s.rect.xy) * 0.5;
    let p = hollow_ring_pos(vi, lo, hi, ins.xy, ins.zw);
    let has_grad = select(0.0, 1.0, s.uv.x != 0.0 || s.uv.y != 0.0);
    return RRectOut(
        to_ndc(p),
        p,
        vec4f(center, half),
        vec4f(s.radius, s.power, has_grad),
        s.color,
        s.color2,
        s.clip,
        s.uv.xy,
        0u,
    );
}

// Unblended solid/gradient interior of a large opaque rounded rectangle:
// zero framebuffer read, zero SDF evaluation.
struct OpaqueFillOut {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    @location(1) @interpolate(flat) min_size: vec4f,
    @location(2) @interpolate(flat) color: vec4f,
    @location(3) @interpolate(flat) color2: vec4f,
    @location(4) @interpolate(flat) grad_flag: vec3f,
};

@vertex
fn vs_opaque_fill(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> OpaqueFillOut {
    let s = shapes[ii];
    let ins = opaque_inscribed(s);
    let p = mix(ins.xy, ins.zw, quad_corner(vi));
    let has_grad = select(0.0, 1.0, s.uv.x != 0.0 || s.uv.y != 0.0);
    return OpaqueFillOut(
        to_ndc(p),
        p,
        vec4f(s.rect.xy, max(s.rect.zw - s.rect.xy, vec2f(1.0))),
        s.color,
        s.color2,
        vec3f(s.uv.xy, has_grad),
    );
}

@fragment
fn fs_opaque_fill(in: OpaqueFillOut) -> @location(0) vec4f {
    if (in.grad_flag.z > 0.5) {
        let t = clamp(dot((in.p - in.min_size.xy) / in.min_size.zw, in.grad_flag.xy), 0.0, 1.0);
        return vec4f(mix(in.color.rgb, in.color2.rgb, t), 1.0);
    }
    return vec4f(in.color.rgb, 1.0);
}

// Cached background copy (10-vertex hollow ring around an immediately-following
// opaque rounded rectangle at `shapes[ii]`, skipping occluded wallpaper pixels).
@vertex
fn vs_bg_copy_cutout(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> @builtin(position) vec4f {
    let s = shapes[ii];
    let ins = opaque_inscribed(s);
    let p = hollow_ring_pos(vi, vec2f(0.0), G.tex_size, ins.xy, ins.zw);
    return to_ndc(p);
}

@fragment
fn fs_bg_copy_cutout(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    return textureLoad(image, vec2i(pos.xy), 0);
}

// Large unmasked rectangular images have a constant texture footprint.
// Keep edge antialiasing and the same premultiplied blend as the general path.
struct ImageOut {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    @location(1) uv: vec2f,
    @location(2) @interpolate(flat) rect: vec4f,
    @location(3) @interpolate(flat) clip: vec4f,
    @location(4) @interpolate(flat) tint: vec4f,
    @location(5) @interpolate(flat) lod: f32,
};

@vertex
fn vs_image(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> ImageOut {
    let s = shapes[ii];
    let c = quad_corner(vi);
    let texels = abs(s.uv.zw - s.uv.xy) * vec2f(textureDimensions(image));
    let ratio = texels / max(s.rect.zw - s.rect.xy, vec2f(1.0));
    var lod = max(log2(max(max(ratio.x, ratio.y), 0.001)), 0.0);
    if (lod < 0.08) {
        lod = 0.0;
    }
    let lo = max(s.rect.xy, floor(s.clip.xy));
    let hi = min(s.rect.zw, ceil(s.clip.zw));
    let p = mix(lo, hi, c);
    let u = (p - s.rect.xy) / max(s.rect.zw - s.rect.xy, vec2f(1e-5));
    return ImageOut(to_ndc(p), p, mix(s.uv.xy, s.uv.zw, u), s.rect, s.clip, s.color, lod);
}

@fragment
fn fs_image(in: ImageOut) -> @location(0) vec4f {
    let t = textureSampleLevel(image, samp, in.uv, in.lod) * in.tint;
    let d = max(in.rect.xy - in.p, in.p - in.rect.zw);
    let a = t.a * edge_aa(max(d.x, d.y)) * clip_coverage(in.clip, in.p);
    return vec4f(t.rgb * a, a);
}

// Full-screen opaque background image covering the entire scene texture
// (including padding), avoiding LoadOp::Clear and framebuffer blending while
// matching Clear + premultiplied blend bit-for-bit.
@vertex
fn vs_opaque_image(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> ImageOut {
    let s = shapes[ii];
    let c = vec2f(f32((vi << 1u) & 2u), f32(vi & 2u));
    let texels = abs(s.uv.zw - s.uv.xy) * vec2f(textureDimensions(image));
    let ratio = texels / max(s.rect.zw - s.rect.xy, vec2f(1.0));
    var lod = max(log2(max(max(ratio.x, ratio.y), 0.001)), 0.0);
    if (lod < 0.08) {
        lod = 0.0;
    }
    let p = c * G.tex_size;
    let u = (p - s.rect.xy) / max(s.rect.zw - s.rect.xy, vec2f(1e-5));
    return ImageOut(to_ndc(p), p, mix(s.uv.xy, s.uv.zw, u), s.rect, s.clip, s.color, lod);
}

@fragment
fn fs_opaque_image(in: ImageOut) -> @location(0) vec4f {
    let d = max(in.rect.xy - in.p, in.p - in.rect.zw);
    let a = edge_aa(max(d.x, d.y)) * clip_coverage(in.clip, in.p);
    let clear = vec3f(G.clear_r, G.clear_g, G.clear_b);
    if (a <= 0.0) {
        return vec4f(clear, 1.0);
    }
    let t = textureSampleLevel(image, samp, in.uv, in.lod).rgb * in.tint.rgb;
    return vec4f(mix(clear, t, a), 1.0);
}
