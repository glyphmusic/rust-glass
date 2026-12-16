// The glass material. Body, half-resolution interior, shadow and plain overlay
// share the same storage data with specialized entry points.
//
// Optics: the surface is flat in the middle and curves down near its outline.
// A ray through the curved part is bent towards the middle, so pixels near the
// edge show the backdrop from further inside (compressed, and mirrored right at
// the rim). `inner_*` controls that bend. `outer_*` adds a thin opposite ring
// that pulls in light from outside the shape, `pinch` a wide opposite zone
// further in, as in a drop with a raised shoulder. Red bends more than blue.

struct Glass {
    bounds: vec4f,
    clip: vec4f,
    // x: 0 bends equally in all directions, 1 only sideways.
    // y: 0 disperses evenly, 1 only in the corners. z: darkness. w: tint follow.
    tint: vec4f,
    shape_start: u32,
    shape_count: u32,
    mask: u32,
    fuse: f32,

    inner_amount: f32,
    inner_height: f32,
    outer_amount: f32,
    outer_height: f32,

    dispersion: f32,
    blur: f32,          // radius in pixels
    magnify: f32,
    opacity: f32,

    face_lo: f32,       // the backdrop range is remapped to lo..hi
    face_hi: f32,
    saturation: f32,
    light_bend: f32,    // extra rotation of the light, radians

    rim: f32,
    rim_width: f32,
    dark_edge: f32,
    light_spill: f32,

    inner_glow: f32,
    inner_shadow: f32,
    brightness: f32,    // even brightening, press feedback
    rim_base: f32,      // part of the rim that does not depend on the light

    pinch: f32,         // outward bend in the middle of the curved part
    pinch_width: f32,
    origin: vec2f,      // center of magnification

    shadow: f32,
    shadow_radius: f32,
    shadow_y: f32,
    shadow_tint: f32,

    glow_pos: vec2f,    // where a press lights the glass
    glow: f32,
    glow_radius: f32,

    // The inside of the body that is drawn at half resolution, in pixels.
    // Empty (zero size) when the whole element is drawn here.
    interior: vec4f,
};

struct GShape {
    center: vec2f,
    half: vec2f,
    radius: vec2f,
    power: f32,
    tint_a: f32,
    tint: vec4f,
};

@group(0) @binding(3) var<storage, read> glasses: array<Glass>;
@group(0) @binding(4) var<storage, read> gshapes: array<GShape>;
@group(1) @binding(0) var backdrop: texture_2d<f32>;

struct VOut {
    @builtin(position) pos: vec4f,
    @location(0) p: vec2f,
    @location(1) @interpolate(flat) i: u32,
    @location(2) @interpolate(flat) light: vec2f,
};

fn glass_light(bend: f32) -> vec2f {
    let cb = cos(bend);
    let sb = sin(bend);
    return vec2f(G.light.x * cb - G.light.y * sb, G.light.x * sb + G.light.y * cb);
}

fn hollow_vertex(vi: u32, lo: vec2f, hi: vec2f, hole_lo: vec2f, hole_hi: vec2f) -> vec2f {
    if (hole_hi.x > hole_lo.x && hole_hi.y > hole_lo.y) {
        let k = (vi / 2u) % 4u;
        let c = vec2f(f32(k == 1u || k == 2u), f32(k >= 2u));
        if (vi % 2u == 0u) {
            return mix(lo, hi, c);
        }
        return mix(hole_lo, hole_hi, c);
    }
    return mix(lo, hi, quad_corner(min(vi, 3u)));
}

// Ten vertices: tight body quad, or a strip around `g.interior` when its
// inside is drawn at half resolution. Shadow is drawn by `vs_shadow`.
@vertex
fn vs(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> VOut {
    let g = glasses[ii];
    let s0 = gshapes[g.shape_start];
    var blo = s0.center - s0.half;
    var bhi = s0.center + s0.half;
    for (var k = 1u; k < g.shape_count; k++) {
        let s = gshapes[g.shape_start + k];
        blo = min(blo, s.center - s.half);
        bhi = max(bhi, s.center + s.half);
    }
    let pad = 2.0 + g.fuse * 0.3;
    let lo = max(max(blo - pad, g.bounds.xy), g.clip.xy);
    let hi = min(min(bhi + pad, g.bounds.zw), g.clip.zw);
    var o: VOut;
    o.p = hollow_vertex(vi, lo, hi, g.interior.xy, g.interior.zw);
    o.pos = to_ndc(o.p);
    o.i = ii;
    o.light = glass_light(g.light_bend);
    return o;
}

// Shadow pass: outer shadow bounds with a hollow cutout inside the solid body.
@vertex
fn vs_shadow(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> VOut {
    let g = glasses[ii];
    let lo = max(g.bounds.xy, g.clip.xy);
    let hi = min(g.bounds.zw, g.clip.zw);
    var hole_lo = vec2f(1.0);
    var hole_hi = vec2f(0.0);
    if (g.shape_count == 1u) {
        let s = gshapes[g.shape_start];
        let r = min(s.radius, s.half);
        let inset = max(r.x, r.y) * 0.30 + 2.0;
        hole_lo = max(s.center - s.half + inset, lo);
        hole_hi = min(s.center + s.half - inset, hi);
    }
    var o: VOut;
    o.p = hollow_vertex(vi, lo, hi, hole_lo, hole_hi);
    o.pos = to_ndc(o.p);
    o.i = ii;
    o.light = vec2f(0.0);
    return o;
}

// Plain backdrop-free glass: full bounds including its own drop shadow.
@vertex
fn vs_plain(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> VOut {
    let g = glasses[ii];
    let lo = max(g.bounds.xy, g.clip.xy);
    let hi = min(g.bounds.zw, g.clip.zw);
    var o: VOut;
    o.p = mix(lo, hi, quad_corner(vi));
    o.pos = to_ndc(o.p);
    o.i = ii;
    o.light = glass_light(g.light_bend);
    return o;
}

struct Field {
    d: f32,
    n: vec2f,
    tint: vec4f,
    half: f32,
};

// Union of the group's shapes with a smooth minimum, so nearby shapes merge
// like drops of liquid.
fn field(start: u32, count: u32, k: f32, p: vec2f) -> Field {
    let s0 = gshapes[start];
    let f0 = sd_squircle(p - s0.center, s0.half, s0.radius, s0.power);
    var f: Field;
    f.d = f0.x;
    f.n = f0.yz;
    f.tint = s0.tint;
    f.half = min(s0.half.x, s0.half.y);
    for (var i = 1u; i < count; i++) {
        let s = gshapes[start + i];
        let b = sd_squircle(p - s.center, s.half, s.radius, s.power);
        let kk = max(k, 0.001);
        let t = clamp(0.5 + 0.5 * (b.x - f.d) / kk, 0.0, 1.0);
        f.n = mix(b.yz, f.n, t);
        f.tint = mix(s.tint, f.tint, t);
        f.half = mix(min(s.half.x, s.half.y), f.half, t);
        f.d = mix(b.x, f.d, t) - kk * t * (1.0 - t);
    }
    if (count > 1u) {
        f.n = f.n / max(length(f.n), 1e-4);
    }
    return f;
}

fn field_d(start: u32, count: u32, k: f32, p: vec2f) -> f32 {
    let s0 = gshapes[start];
    var d = sd_squircle(p - s0.center, s0.half, s0.radius, s0.power).x;
    for (var i = 1u; i < count; i++) {
        let s = gshapes[start + i];
        let b = sd_squircle(p - s.center, s.half, s.radius, s.power).x;
        let kk = max(k, 0.001);
        let t = clamp(0.5 + 0.5 * (b - d) / kk, 0.0, 1.0);
        d = mix(b, d, t) - kk * t * (1.0 - t);
    }
    return d;
}

// Profile of a quarter circle bevel: 1 at the rim, falling steeply to 0 at the
// end of the curved part.
fn bevel(t: f32) -> f32 {
    let u = 1.0 - clamp(t, 0.0, 1.0);
    return 1.0 - sqrt(max(1.0 - u * u, 0.0));
}

// Displacement along the outward normal at `depth` pixels below the outline.
// `w` widens the curved part for one color.
fn lens(g: Glass, depth: f32, side: f32, w: f32) -> f32 {
    let wide = clamp(1.0 + 1.5 * w, 0.4, 3.0);
    var d = g.outer_amount * bevel(depth / max(g.outer_height, 0.5))
        - g.inner_amount * mix(1.0, side, g.tint.x) * bevel(depth / max(g.inner_height * wide, 0.5));
    if (g.pinch > 0.0) {
        let h = sin(3.14159265 * clamp(depth / max(g.pinch_width, 1.0), 0.0, 1.0));
        d += g.pinch * (1.0 + 0.3 * w) * mix(1.0, 1.0 - side, g.tint.x) * h * h;
    }
    return d;
}

fn gauss(x: f32) -> f32 {
    return exp(-x * x);
}

// Exact B-spline bicubic lookup on mip `lod` (an integer in 0..5).
// `G.tex_size` is a multiple of 32, so mip dimensions are `G.tex_size * scale`.
fn bicubic_at(q: vec2f, lod: f32, scale: f32, inv_dim: vec2f) -> vec3f {
    let x = q * scale - 0.5;
    let f = fract(x);
    let i = floor(x);
    let f2 = f * f;
    let f3 = f2 * f;
    let omf = 1.0 - f;
    let w0 = omf * omf * omf * (1.0 / 6.0);
    let w1 = (4.0 - 6.0 * f2 + 3.0 * f3) * (1.0 / 6.0);
    let w3 = f3 * (1.0 / 6.0);
    let w2 = 1.0 - w0 - w1 - w3;
    let g0 = w0 + w1;
    let g1 = w2 + w3;
    let h0 = (i - 0.5 + w1 / g0) * inv_dim;
    let h1 = (i + 1.5 + w3 / g1) * inv_dim;
    let a = textureSampleLevel(backdrop, samp, vec2f(h0.x, h0.y), lod).rgb;
    let b = textureSampleLevel(backdrop, samp, vec2f(h1.x, h0.y), lod).rgb;
    let c = textureSampleLevel(backdrop, samp, vec2f(h0.x, h1.y), lod).rgb;
    let d = textureSampleLevel(backdrop, samp, vec2f(h1.x, h1.y), lod).rgb;
    return mix(mix(d, c, g0.x), mix(b, a, g0.x), g0.y);
}

// Exact B-spline bicubic lookup plus finite-difference chromatic shift from
// the 4 already-fetched taps, avoiding 2 extra bicubic lookups when `delta`
// is small in mip texels.
fn bicubic_disp_at(q: vec2f, delta: vec2f, lod: f32, scale: f32, inv_dim: vec2f) -> vec3f {
    let x = q * scale - 0.5;
    let f = fract(x);
    let i = floor(x);
    let f2 = f * f;
    let f3 = f2 * f;
    let omf = 1.0 - f;
    let w0 = omf * omf * omf * (1.0 / 6.0);
    let w1 = (4.0 - 6.0 * f2 + 3.0 * f3) * (1.0 / 6.0);
    let w3 = f3 * (1.0 / 6.0);
    let w2 = 1.0 - w0 - w1 - w3;
    let g0 = w0 + w1;
    let g1 = w2 + w3;
    let o0 = w1 / g0;
    let o1 = w3 / g1;
    let h0 = (i - 0.5 + o0) * inv_dim;
    let h1 = (i + 1.5 + o1) * inv_dim;
    let a = textureSampleLevel(backdrop, samp, vec2f(h0.x, h0.y), lod).rgb;
    let b = textureSampleLevel(backdrop, samp, vec2f(h1.x, h0.y), lod).rgb;
    let c = textureSampleLevel(backdrop, samp, vec2f(h0.x, h1.y), lod).rgb;
    let d = textureSampleLevel(backdrop, samp, vec2f(h1.x, h1.y), lod).rgb;
    let val = mix(mix(d, c, g0.x), mix(b, a, g0.x), g0.y);
    let span = vec2f(2.0) + o1 - o0;
    let gx = mix(d - c, b - a, g0.y) / span.x;
    let gy = mix(d - b, c - a, g0.x) / span.y;
    let dt = delta * scale;
    let dc = gx * dt.x + gy * dt.y;
    return clamp(vec3f(val.r + dc.r, val.g, val.b - dc.b), vec3f(0.0), vec3f(1.0));
}

struct BgLod {
    lod: f32,
    l0: f32,
    l1: f32,
    frac: f32,
    s0: f32,
    s1: f32,
    inv0: vec2f,
    inv1: vec2f,
    sharp: bool,
    single: bool,
};

fn prep_bg(r: f32) -> BgLod {
    var b: BgLod;
    let inv_tex = 1.0 / G.tex_size;
    b.sharp = r < 0.35;
    b.lod = clamp(log2(1.0 + r * 0.75), 0.0, 5.0);
    b.l0 = floor(b.lod);
    b.l1 = min(b.l0 + 1.0, 5.0);
    b.frac = b.lod - b.l0;
    if (b.frac > 0.95) {
        b.l0 = b.l1;
        b.frac = 0.0;
        b.single = true;
    } else {
        b.single = b.frac < 0.04;
    }
    b.s0 = exp2(-b.l0);
    b.s1 = exp2(-b.l1);
    b.inv0 = inv_tex * exp2(b.l0);
    b.inv1 = inv_tex * exp2(b.l1);
    return b;
}

fn sample_bg_prepped(p: vec2f, b: BgLod) -> vec3f {
    let q = clamp(p, vec2f(0.5), G.size - 0.5);
    if (b.sharp) {
        return textureSampleLevel(backdrop, samp, q / G.tex_size, 0.0).rgb;
    }
    if (G.quality > 1.5) {
        return textureSampleLevel(backdrop, samp, q / G.tex_size, b.lod).rgb;
    }
    if (b.single) {
        if (b.l0 < 0.5) {
            return textureSampleLevel(backdrop, samp, q / G.tex_size, 0.0).rgb;
        }
        return bicubic_at(q, b.l0, b.s0, b.inv0);
    }
    var first: vec3f;
    if (b.l0 < 0.5) {
        first = textureSampleLevel(backdrop, samp, q / G.tex_size, 0.0).rgb;
    } else {
        first = bicubic_at(q, b.l0, b.s0, b.inv0);
    }
    return mix(first, bicubic_at(q, b.l1, b.s1, b.inv1), b.frac);
}

fn sample_bg_disp(p: vec2f, delta: vec2f, b: BgLod) -> vec3f {
    let q = clamp(p, vec2f(0.5), G.size - 0.5);
    if (b.single) {
        return bicubic_disp_at(q, delta, b.l0, b.s0, b.inv0);
    }
    let c0 = bicubic_disp_at(q, delta, b.l0, b.s0, b.inv0);
    let c1 = bicubic_disp_at(q, delta, b.l1, b.s1, b.inv1);
    return mix(c0, c1, b.frac);
}

// Backdrop at pixel `p`, blurred with a radius of about `r` pixels.
fn sample_bg(p: vec2f, r: f32) -> vec3f {
    let q = clamp(p, vec2f(0.5), G.size - 0.5);
    if (r < 0.35) {
        return textureSampleLevel(backdrop, samp, q / G.tex_size, 0.0).rgb;
    }
    let lod = clamp(log2(1.0 + r * 0.75), 0.0, 5.0);
    if (G.quality > 1.5) {
        return textureSampleLevel(backdrop, samp, q / G.tex_size, lod).rgb;
    }
    var l0 = floor(lod);
    let frac = lod - l0;
    let inv_tex = 1.0 / G.tex_size;
    if (frac > 0.95) {
        l0 = min(l0 + 1.0, 5.0);
        return bicubic_at(q, l0, exp2(-l0), inv_tex * exp2(l0));
    }
    if (frac < 0.04) {
        if (l0 < 0.5) {
            return textureSampleLevel(backdrop, samp, q * inv_tex, 0.0).rgb;
        }
        return bicubic_at(q, l0, exp2(-l0), inv_tex * exp2(l0));
    }
    var first: vec3f;
    if (l0 < 0.5) {
        first = textureSampleLevel(backdrop, samp, q * inv_tex, 0.0).rgb;
    } else {
        first = bicubic_at(q, l0, exp2(-l0), inv_tex * exp2(l0));
    }
    let l1 = min(l0 + 1.0, 5.0);
    return mix(first, bicubic_at(q, l1, exp2(-l1), inv_tex * exp2(l1)), frac);
}

// Cheaper version for very soft lookups (shadow tint, light spill):
// one bilinear tap on a heavily tent-blurred mip level.
fn sample_wide(p: vec2f, r: f32) -> vec3f {
    let q = clamp(p, vec2f(0.5), G.size - 0.5);
    let lod = clamp(round(log2(1.0 + r * 0.75)), 0.0, 5.0);
    return textureSampleLevel(backdrop, samp, q / G.tex_size, lod).rgb;
}

// Bicubic wide lookup for high-gain edges (`dark_edge` with vibrance 10x).
fn sample_wide_cubic(p: vec2f, r: f32) -> vec3f {
    let q = clamp(p, vec2f(0.5), G.size - 0.5);
    let lod = clamp(round(log2(1.0 + r * 0.75)), 0.0, 5.0);
    if (G.quality > 1.5) {
        return textureSampleLevel(backdrop, samp, q / G.tex_size, lod).rgb;
    }
    return bicubic_at(q, lod, exp2(-lod), exp2(lod) / G.tex_size);
}

// Exact B-spline bicubic lookup with optional in-register chromatic dispersion
// from the same 4 bilinear taps (zero duplicate texture instructions in ISA).
fn bicubic_opt_disp(q: vec2f, delta: vec2f, has_disp: bool, lod: f32, scale: f32, inv_dim: vec2f) -> vec3f {
    let x = q * scale - 0.5;
    let f = fract(x);
    let i = floor(x);
    let f2 = f * f;
    let f3 = f2 * f;
    let omf = 1.0 - f;
    let w0 = omf * omf * omf * (1.0 / 6.0);
    let w1 = (4.0 - 6.0 * f2 + 3.0 * f3) * (1.0 / 6.0);
    let w3 = f3 * (1.0 / 6.0);
    let w2 = 1.0 - w0 - w1 - w3;
    let g0 = w0 + w1;
    let g1 = w2 + w3;
    let o0 = w1 / g0;
    let o1 = w3 / g1;
    let h0 = (i - 0.5 + o0) * inv_dim;
    let h1 = (i + 1.5 + o1) * inv_dim;
    let a = textureSampleLevel(backdrop, samp, vec2f(h0.x, h0.y), lod).rgb;
    let b = textureSampleLevel(backdrop, samp, vec2f(h1.x, h0.y), lod).rgb;
    let c = textureSampleLevel(backdrop, samp, vec2f(h0.x, h1.y), lod).rgb;
    let d = textureSampleLevel(backdrop, samp, vec2f(h1.x, h1.y), lod).rgb;
    let val = mix(mix(d, c, g0.x), mix(b, a, g0.x), g0.y);
    if (!has_disp) {
        return val;
    }
    let span = vec2f(2.0) + o1 - o0;
    let gx = mix(d - c, b - a, g0.y) / span.x;
    let gy = mix(d - b, c - a, g0.x) / span.y;
    let dt = delta * scale;
    let dc = gx * dt.x + gy * dt.y;
    return clamp(vec3f(val.r + dc.r, val.g, val.b - dc.b), vec3f(0.0), vec3f(1.0));
}

// Blurred glass sampling: dominant mip with exact B-spline bicubic (+ optional
// in-register chromatic dispersion), minor mip with bilinear blend (5 taps).
fn sample_blurred(p: vec2f, delta: vec2f, has_disp: bool, r: f32) -> vec3f {
    let q = clamp(p, vec2f(0.5), G.size - 0.5);
    let inv_tex = 1.0 / G.tex_size;
    let lod = clamp(log2(1.0 + r * 0.75), 0.0, 5.0);
    if (G.quality > 1.5) {
        return textureSampleLevel(backdrop, samp, q * inv_tex, lod).rgb;
    }
    var l0 = floor(lod);
    let l1 = min(l0 + 1.0, 5.0);
    let frac = lod - l0;
    if (frac > 0.95) {
        l0 = l1;
        return bicubic_opt_disp(q, delta, has_disp, l0, exp2(-l0), inv_tex * exp2(l0));
    }
    if (frac < 0.04) {
        return bicubic_opt_disp(q, delta, has_disp, l0, exp2(-l0), inv_tex * exp2(l0));
    }
    if (frac >= 0.5) {
        let c1 = bicubic_opt_disp(q, delta, has_disp, l1, exp2(-l1), inv_tex * exp2(l1));
        let c0 = textureSampleLevel(backdrop, samp, q * inv_tex, l0).rgb;
        return mix(c0, c1, frac);
    }
    let c0 = bicubic_opt_disp(q, delta, has_disp, l0, exp2(-l0), inv_tex * exp2(l0));
    let c1 = textureSampleLevel(backdrop, samp, q * inv_tex, l1).rgb;
    return mix(c0, c1, frac);
}

fn vibrance(c: vec3f, s: f32) -> vec3f {
    return max(mix(vec3f(luma(c)), c, s), vec3f(0.0));
}

// Dedicated shadow shader: low register pressure, hollow cutout over body.
@fragment
fn fs_shadow(in: VOut) -> @location(0) vec4f {
    let g = glasses[in.i];
    let p = in.p;
    let f = field(g.shape_start, g.shape_count, g.fuse, p);
    let d = f.d;
    if (d <= -0.72) {
        discard;
    }
    let ds = field_d(g.shape_start, g.shape_count, g.fuse, p - vec2f(0.0, g.shadow_y));
    let soft = 1.0 / (1.0 + exp(ds / (g.shadow_radius * 0.38)));
    let contact = exp(-max(d, 0.0) / (1.2 * G.ppp)) * min(g.dark_edge, 0.3) * 0.30;
    let a = clamp(g.shadow * soft + contact * g.opacity, 0.0, 1.0);
    if (a <= 0.0005) {
        discard;
    }
    var rgb = vec3f(0.0);
    if (g.shadow_tint > 0.0 && a > 0.004 && G.quality < 1.5) {
        let q = p - f.n * (max(d, 0.0) + f.half * 0.95);
        let spread_px = max(f.half * 1.6, 10.0 * G.ppp);
        let bg = vibrance(sample_wide(mix(q, g.origin, 0.55), spread_px), 2.4);
        rgb = min(bg * bg * 1.05, vec3f(1.0)) * g.shadow_tint;
    }
    let m = mask_coverage(g.mask, p) * clip_coverage(g.clip, p);
    if (m <= 0.0) {
        discard;
    }
    // Exact compensation on the AA edge when a partial mask (0 < m < 1) fades
    // both shadow and body, matching combined premultiplied output exactly.
    var ma = a * m;
    if (d < 0.72 && m > 0.0 && m < 1.0) {
        let ba = edge_aa(d) * smoothstep(0.0, 0.25, g.opacity);
        ma = ma * (1.0 - ba) / max(1.0 - m * ba, 1e-4);
    }
    return vec4f(rgb * ma, ma);
}

// The inside of large blurred glass is smooth, so it is shaded at half
// resolution into its own Rgb10a2 target and scaled up. The full size draw
// then only covers the edge around it.
@vertex
fn vs_half(@builtin(vertex_index) vi: u32, @builtin(instance_index) ii: u32) -> VOut {
    let g = glasses[ii];
    // Two pixels more than the inside, for the filter that scales it up.
    let r = g.interior + vec4f(-2.0, -2.0, 2.0, 2.0);
    var o: VOut;
    o.p = mix(r.xy, r.zw, quad_corner(vi));
    o.pos = to_ndc(o.p);
    o.i = ii;
    o.light = glass_light(g.light_bend);
    return o;
}

// Lean half-resolution interior shader: single shape, no shadow/lens/rim/edge.
@fragment
fn fs_half(in: VOut) -> @location(0) vec4f {
    let g = glasses[in.i];
    let p = in.p;
    let op = g.opacity;
    let base = g.origin + (p - g.origin) / max(g.magnify, 0.05);
    var c = sample_bg(base, g.blur);

    let s0 = gshapes[g.shape_start];
    let need_dist = (g.light_spill > 0.0 && G.quality < 1.5)
        || g.inner_shadow > 0.0
        || g.inner_glow > 0.0;
    var depth = 0.0;
    var n = vec2f(0.0);
    let f_half = min(s0.half.x, s0.half.y);
    if (need_dist) {
        let f0 = sd_squircle(p - s0.center, s0.half, s0.radius, s0.power);
        depth = max(-f0.x, 0.0);
        n = f0.yz;
    }

    if (g.light_spill > 0.0 && G.quality < 1.5) {
        let e = g.light_spill * (1.0 - 0.5 * g.tint.z) * exp(-depth / max(g.inner_height * 0.8, 1.0));
        if (e > 0.008) {
            let q = p + n * (g.inner_height * 0.8 + 6.0 * G.ppp);
            c = mix(c, vibrance(sample_wide(q, 14.0 * G.ppp), 1.5), e);
        }
    }

    c = vibrance(c, mix(1.0, g.saturation, op));
    let lum = luma(c);
    let lo = mix(0.0, g.face_lo, op);
    let hi = mix(1.0, g.face_hi, op);
    c = vec3f(lo) + c * (hi - lo);

    let ta = s0.tint.a * op;
    if (ta > 0.0) {
        let toned = s0.tint.rgb * (0.86 + 0.26 * lum) + vec3f(0.05 * lum);
        c = mix(c, mix(s0.tint.rgb, toned, g.tint.a), ta);
    }

    if (g.inner_shadow > 0.0 || g.inner_glow > 0.0) {
        let body = max(min(f_half * 0.95, 34.0 * G.ppp), 1.0);
        if (depth < body) {
            let facing = dot(n, in.light);
            let near = max(facing, 0.0);
            let far = max(-facing, 0.0);
            let e = 1.0 - smoothstep(0.0, body, depth);
            c = c * (1.0 - g.inner_shadow * e * e * near * op);
            c = mix(c, vec3f(1.0), g.inner_glow * e * e * far * op);
        }
    }

    c = mix(c, vec3f(1.0), g.brightness * op);
    if (g.glow > 0.001) {
        let q = (p - g.glow_pos) / max(g.glow_radius, 1.0);
        let w = g.glow * exp(-dot(q, q) * 1.6);
        let press = w * mix(0.42, 0.30, g.tint.z);
        c = mix(c, vec3f(1.0), clamp(press, 0.0, 0.62) * op);
    }
    return vec4f(clamp(c, vec3f(0.0), vec3f(1.0)), 1.0);
}

// Body-only glass fragment shader (shadow is handled by `fs_shadow`).
@fragment
fn fs(in: VOut) -> @location(0) vec4f {
    let g = glasses[in.i];
    let p = in.p;
    let f = field(g.shape_start, g.shape_count, g.fuse, p);
    let d = f.d;
    let cov = edge_aa(d);
    if (cov <= 0.0) {
        discard;
    }
    let m = mask_coverage(g.mask, p) * clip_coverage(g.clip, p);
    if (m <= 0.0) {
        discard;
    }
    let n = f.n;
    let depth = max(-d, 0.0);
    let op = g.opacity;

    // Fast path for pure blur overlays (`Material::blur`).
    if (g.inner_amount == 0.0 && g.outer_amount == 0.0 && g.pinch == 0.0
        && g.rim == 0.0 && g.dark_edge == 0.0 && g.light_spill == 0.0
        && g.inner_glow == 0.0 && g.inner_shadow == 0.0
        && f.tint.a == 0.0 && g.glow <= 0.001 && g.brightness == 0.0
        && abs(g.saturation - 1.0) < 0.001 && g.face_lo == 0.0 && g.face_hi == 1.0) {
        let blur = g.blur * mix(0.45, 1.0, smoothstep(0.0, max(g.inner_height, 1.0), depth));
        let base = g.origin + (p - g.origin) / max(g.magnify, 0.05);
        var c = sample_bg(base, blur);
        let band_w = max(min(g.inner_height * 0.55, f.half * 0.5), 2.0 * G.ppp);
        if (depth < band_w && g.tint.z < 0.999) {
            let band = 1.0 - smoothstep(0.0, band_w, depth);
            let toward = mix(vec3f(0.0), vec3f(1.0), g.tint.z);
            c = mix(c, toward, band * band * mix(0.05, 0.0, g.tint.z) * op);
        }
        let a = cov * smoothstep(0.0, 0.25, op) * m;
        return vec4f(clamp(c, vec3f(0.0), vec3f(1.0)) * a, a);
    }

    let facing = dot(n, in.light);
    let near = max(facing, 0.0);
    let far = max(-facing, 0.0);

    // Lens. Dispersion flips on the far side, where light leaves the body.
    let even = mix(1.0, -0.55, smoothstep(0.0, 0.5, far));
    let dispersion = g.dispersion * even * (1.0 - g.tint.y);
    let corner = g.dispersion * 2.0 * n.x * n.y * g.tint.y;
    let base = g.origin + (p - g.origin) / max(g.magnify, 0.05);
    let side = n.x * n.x * n.x * n.x;
    let side_mix = mix(1.0, side, g.tint.x);
    let inv_outer = 1.0 / max(g.outer_height, 0.5);
    let inv_inner = 1.0 / max(g.inner_height, 0.5);
    var shift = g.outer_amount * bevel(depth * inv_outer)
        - g.inner_amount * side_mix * bevel(depth * inv_inner);
    if (g.pinch > 0.0) {
        let h = sin(3.14159265 * clamp(depth / max(g.pinch_width, 1.0), 0.0, 1.0));
        shift += g.pinch * mix(1.0, 1.0 - side, g.tint.x) * h * h;
    }
    // The rim of real glass stays clearer than its body.
    var blur = g.blur * mix(0.45, 1.0, smoothstep(0.0, max(g.inner_height, 1.0), depth));
    var foot = 1.0;
    if (blur < 6.0) {
        foot = abs(1.0 - lens(g, depth + 0.5, side, 0.0) + lens(g, max(depth - 0.5, 0.0), side, 0.0));
    }

    var c: vec3f;
    let spread = abs(shift * dispersion) + abs(corner) * 4.0 * step(depth, max(g.pinch_width, g.inner_height));
    if (blur < 3.0 && (spread > 0.35 || foot > 1.3) && G.quality < 1.5) {
        var sum = vec3f(0.0);
        var wsum = vec3f(0.0);
        let rr = max(select(blur, 0.0, blur < 1.2), min(foot * 0.09, 2.0));
        let lod = select(0.0, clamp(log2(1.0 + rr * 0.75), 0.0, 5.0), rr >= 0.35);
        let inv_tex = 1.0 / G.tex_size;
        let max_q = G.size - 0.5;
        let simple_lens = g.pinch == 0.0 && abs(corner) < 0.001;
        // Wide rainbows need more steps to stay smooth.
        let steps = select(8, 16, abs(corner) > 0.1);
        let inv_steps = 1.0 / f32(steps);
        for (var i = 0; i < steps; i++) {
            let t = (f32(i) + 0.5) * inv_steps;
            // Wavelength and sub pixel depth run through different orders.
            let sub = (f32((i * 5 + 2) % steps) + 0.5) * inv_steps - 0.5;
            let w = max(vec3f(1.0) - abs(vec3f(t) - vec3f(0.0, 0.5, 1.0)) * 1.9, vec3f(0.0));
            let hue = 1.0 - 2.0 * t;
            let dp = max(depth + sub, 0.0);
            var ld: f32;
            if (simple_lens) {
                ld = g.outer_amount * bevel(dp * inv_outer) - g.inner_amount * side_mix * bevel(dp * inv_inner);
            } else {
                ld = lens(g, dp, side, corner * hue);
            }
            let k = ld * (1.0 + dispersion * hue) - sub;
            let q = clamp(base + n * k, vec2f(0.5), max_q);
            sum += textureSampleLevel(backdrop, samp, q * inv_tex, lod).rgb * w;
            wsum += w;
        }
        c = sum / wsum;
    } else {
        blur = max(blur, min((foot - 1.0) * 0.4, 6.0));
        if (spread > 0.35 && G.quality < 1.5) {
            let bg = prep_bg(blur);
            let delta = n * (shift * dispersion);
            if (!bg.sharp && bg.l0 >= 1.0 && abs(shift * dispersion) * bg.s0 <= 0.75) {
                c = sample_bg_disp(base + n * shift, delta, bg);
            } else {
                c.r = sample_bg_prepped(base + n * shift + delta, bg).r;
                c.g = sample_bg_prepped(base + n * shift, bg).g;
                c.b = sample_bg_prepped(base + n * shift - delta, bg).b;
            }
        } else {
            c = sample_bg(base + n * shift, blur);
        }
    }

    // Light from the wider surroundings spills onto the edge.
    if (g.light_spill > 0.0 && G.quality < 1.5) {
        let e = g.light_spill * (1.0 - 0.5 * g.tint.z) * exp(-depth / max(g.inner_height * 0.8, 1.0));
        if (e > 0.008) {
            let q = p + n * (g.inner_height * 0.8 + 6.0 * G.ppp);
            c = mix(c, vibrance(sample_wide(q, 14.0 * G.ppp), 1.5), e);
        }
    }

    // Screen-space reflection across the curved rim. Mirror the sample
    // depth outside the boundary, with a small offset for glass thickness.
    // Stay within the existing capture reach and available mip levels.
    let bevel_width = min(g.outer_height, 0.35 * g.inner_height);
    if (depth < bevel_width && g.outer_amount > 0.0 && G.quality < 1.5) {
        let t = depth / max(bevel_width, 0.001);
        let reflected = p + n * (2.0 * depth + g.outer_amount);
        let uv = clamp(reflected, vec2f(0.5), G.size - 0.5) / G.tex_size;
        let lod = clamp(log2(1.0 + 0.75 * g.blur * 0.45), 0.0, 5.0);
        let echo = textureSampleLevel(backdrop, samp, uv, lod).rgb;
        // Schlick-style grazing response, fading into the flat center.
        let grazing = 1.0 - t;
        let fresnel = 0.04 + 0.96 * pow(grazing, 5.0);
        let strength = (0.18 + 0.48 * fresnel) * (1.0 - smoothstep(0.35, 1.0, t));
        c = mix(c, echo, strength * op * clamp(g.rim, 0.0, 1.0));
    }

    // Face: vibrancy, range compression, tint.
    c = vibrance(c, mix(1.0, g.saturation, op));
    let lum = luma(c);
    let lo = mix(0.0, g.face_lo, op);
    let hi = mix(1.0, g.face_hi, op);
    c = vec3f(lo) + c * (hi - lo);

    let ta = f.tint.a * op;
    if (ta > 0.0) {
        // Colored glass keeps its hue but follows the brightness behind it.
        let toned = f.tint.rgb * (0.86 + 0.26 * lum) + vec3f(0.05 * lum);
        c = mix(c, mix(f.tint.rgb, toned, g.tint.a), ta);
    }

    // Directional light. The near side gets a soft shade, the far side the
    // light that was focused through the body.
    if (g.inner_shadow > 0.0 || g.inner_glow > 0.0) {
        let body = max(min(f.half * 0.95, 34.0 * G.ppp), 1.0);
        if (depth < body) {
            let e = 1.0 - smoothstep(0.0, body, depth);
            c = c * (1.0 - g.inner_shadow * e * e * near * op);
            c = mix(c, vec3f(1.0), g.inner_glow * e * e * far * op);
        }
    }

    // Dark line just inside the outline, then the specular rim on top.
    let sd = -d;
    if (g.dark_edge > 0.0 && sd < 3.0 * G.ppp + 2.0) {
        let edge = gauss(max(sd - 0.18 * G.ppp, 0.0) / max(0.40 * G.ppp, 0.7));
        if (edge > 0.01) {
            let q = mix(p - n * f.half, g.origin, 0.8);
            let body_c = vibrance(sample_wide_cubic(q, max(f.half * 0.85, 6.0 * G.ppp)), 10.0);
            let k = g.dark_edge * edge * op * (1.0 - 0.92 * smoothstep(0.1, 0.8, far));
            c = mix(c, body_c * 0.5, k);
        }
    }
    // The end of the glass: a soft band where the surface curves away.
    let band_w = max(min(g.inner_height * 0.55, f.half * 0.5), 2.0 * G.ppp);
    if (depth < band_w && g.tint.z < 0.999) {
        let band = 1.0 - smoothstep(0.0, band_w, depth);
        let toward = mix(vec3f(0.0), vec3f(1.0), g.tint.z);
        c = mix(c, toward, band * band * mix(0.05, 0.0, g.tint.z) * op);
    }

    // The specular rim: a fine line that fades softly into the body.
    var profile = 0.0;
    var lift = 0.30;
    if (g.rim > 0.0 || g.glow > 0.001) {
        let rw = max(g.rim_width, 0.9);
        if (sd < rw * 18.0 + 4.0) {
            let line = gauss((sd - rw * 0.55) / (rw * 0.68));
            let soft = exp(-max(sd, 0.0) / (rw * 3.2));
            profile = 0.55 * line + 0.45 * soft * (1.0 - 0.5 * g.tint.z);
        }
        lift = mix(0.30, 0.48, smoothstep(0.08, 0.65, luma(c)));
        if (g.rim > 0.0 && (profile > 0.001 || (g.inner_glow > 0.0 && depth < 14.0 * G.ppp))) {
            let halo = exp(-depth / max(2.0 * G.ppp, 0.8)) * min(g.inner_glow * 2.4, 0.6) * smoothstep(0.0, 0.5, far);
            let dir = select(pow(far, 1.2), (1.0 - 0.9 * g.dark_edge) * pow(near, 1.6), facing > 0.0);
            let key = g.rim_base + (1.0 - g.rim_base) * min(dir, 1.0);
            let rim_rgb = mix(c, vec3f(1.0), lift);
            let rim_a = clamp(g.rim * (key * profile + dir * halo), 0.0, 1.0) * op;
            c = mix(c, rim_rgb, rim_a);
        }
    }

    c = mix(c, vec3f(1.0), g.brightness * op);

    // Press light: spreads from the touch through the body and catches
    // the rim nearby.
    if (g.glow > 0.001) {
        let q = (p - g.glow_pos) / max(g.glow_radius, 1.0);
        let w = g.glow * exp(-dot(q, q) * 1.6);
        let press = w * mix(0.42, 0.30, g.tint.z);
        let catch_light = w * profile * 0.35 * lift;
        c = mix(c, vec3f(1.0), clamp(press + catch_light, 0.0, 0.62) * op);
    }

    let fade = smoothstep(0.0, 0.25, op);
    let a = cov * fade * m;
    return vec4f(clamp(c, vec3f(0.0), vec3f(1.0)) * a, a);
}

// Specialized lean shader for single-shape blurred glass (`REGULAR`, `THICK`,
// panels, buttons, text fields): no 8/16-tap clear loop, no multi-shape loop,
// no pinch/corner-dispersion, low VGPR pressure for high wave occupancy.
@fragment
fn fs_blurred(in: VOut) -> @location(0) vec4f {
    let g = glasses[in.i];
    let p = in.p;
    let s0 = gshapes[g.shape_start];
    let f0 = sd_squircle(p - s0.center, s0.half, s0.radius, s0.power);
    let d = f0.x;
    let cov = edge_aa(d);
    if (cov <= 0.0) {
        discard;
    }
    let m = mask_coverage(g.mask, p) * clip_coverage(g.clip, p);
    if (m <= 0.0) {
        discard;
    }
    let n = f0.yz;
    let f_half = min(s0.half.x, s0.half.y);
    let depth = max(-d, 0.0);
    let op = g.opacity;

    let facing = dot(n, in.light);
    let near = max(facing, 0.0);
    let far = max(-facing, 0.0);

    let even = mix(1.0, -0.55, smoothstep(0.0, 0.5, far));
    let dispersion = g.dispersion * even;
    let base = g.origin + (p - g.origin) / max(g.magnify, 0.05);
    let side = n.x * n.x * n.x * n.x;
    let side_mix = mix(1.0, side, g.tint.x);
    let inv_outer = 1.0 / max(g.outer_height, 0.5);
    let inv_inner = 1.0 / max(g.inner_height, 0.5);
    let shift = g.outer_amount * bevel(depth * inv_outer)
        - g.inner_amount * side_mix * bevel(depth * inv_inner);
    var blur = g.blur * mix(0.45, 1.0, smoothstep(0.0, max(g.inner_height, 1.0), depth));
    if (blur < 6.0) {
        let s_p = g.outer_amount * bevel((depth + 0.5) * inv_outer)
            - g.inner_amount * side_mix * bevel((depth + 0.5) * inv_inner);
        let d_m = max(depth - 0.5, 0.0);
        let s_m = g.outer_amount * bevel(d_m * inv_outer)
            - g.inner_amount * side_mix * bevel(d_m * inv_inner);
        let foot = abs(1.0 - s_p + s_m);
        blur = max(blur, min((foot - 1.0) * 0.4, 6.0));
    }
    let spread = abs(shift * dispersion);
    let has_disp = spread > 0.35 && G.quality < 1.5;
    let delta = n * (shift * dispersion);
    var c = sample_blurred(base + n * shift, delta, has_disp, blur);

    if (g.light_spill > 0.0 && G.quality < 1.5) {
        let e = g.light_spill * (1.0 - 0.5 * g.tint.z) * exp(-depth / max(g.inner_height * 0.8, 1.0));
        if (e > 0.008) {
            let q = p + n * (g.inner_height * 0.8 + 6.0 * G.ppp);
            c = mix(c, vibrance(sample_wide(q, 14.0 * G.ppp), 1.5), e);
        }
    }

    let bevel_width = min(g.outer_height, 0.35 * g.inner_height);
    if (depth < bevel_width && g.outer_amount > 0.0 && G.quality < 1.5) {
        let t = depth / max(bevel_width, 0.001);
        let reflected = p + n * (2.0 * depth + g.outer_amount);
        let uv = clamp(reflected, vec2f(0.5), G.size - 0.5) / G.tex_size;
        let lod = clamp(log2(1.0 + 0.75 * g.blur * 0.45), 0.0, 5.0);
        let echo = textureSampleLevel(backdrop, samp, uv, lod).rgb;
        let grazing = 1.0 - t;
        let g2 = grazing * grazing;
        let fresnel = 0.04 + 0.96 * g2 * g2 * grazing;
        let strength = (0.18 + 0.48 * fresnel) * (1.0 - smoothstep(0.35, 1.0, t));
        c = mix(c, echo, strength * op * clamp(g.rim, 0.0, 1.0));
    }

    c = vibrance(c, mix(1.0, g.saturation, op));
    let lum = luma(c);
    let lo = mix(0.0, g.face_lo, op);
    let hi = mix(1.0, g.face_hi, op);
    c = vec3f(lo) + c * (hi - lo);

    let ta = s0.tint.a * op;
    if (ta > 0.0) {
        let toned = s0.tint.rgb * (0.86 + 0.26 * lum) + vec3f(0.05 * lum);
        c = mix(c, mix(s0.tint.rgb, toned, g.tint.a), ta);
    }

    if (g.inner_shadow > 0.0 || g.inner_glow > 0.0) {
        let body = max(min(f_half * 0.95, 34.0 * G.ppp), 1.0);
        if (depth < body) {
            let e = 1.0 - smoothstep(0.0, body, depth);
            c = c * (1.0 - g.inner_shadow * e * e * near * op);
            c = mix(c, vec3f(1.0), g.inner_glow * e * e * far * op);
        }
    }

    let sd = -d;
    if (g.dark_edge > 0.0 && sd < 3.0 * G.ppp + 2.0) {
        let edge = gauss(max(sd - 0.18 * G.ppp, 0.0) / max(0.40 * G.ppp, 0.7));
        if (edge > 0.01) {
            let q = mix(p - n * f_half, g.origin, 0.8);
            let body_c = vibrance(sample_wide_cubic(q, max(f_half * 0.85, 6.0 * G.ppp)), 10.0);
            let k = g.dark_edge * edge * op * (1.0 - 0.92 * smoothstep(0.1, 0.8, far));
            c = mix(c, body_c * 0.5, k);
        }
    }
    let band_w = max(min(g.inner_height * 0.55, f_half * 0.5), 2.0 * G.ppp);
    if (depth < band_w && g.tint.z < 0.999) {
        let band = 1.0 - smoothstep(0.0, band_w, depth);
        let toward = mix(vec3f(0.0), vec3f(1.0), g.tint.z);
        c = mix(c, toward, band * band * mix(0.05, 0.0, g.tint.z) * op);
    }

    var profile = 0.0;
    var lift = 0.30;
    if (g.rim > 0.0 || g.glow > 0.001) {
        let rw = max(g.rim_width, 0.9);
        if (sd < rw * 18.0 + 4.0) {
            let line = gauss((sd - rw * 0.55) / (rw * 0.68));
            let soft = exp(-max(sd, 0.0) / (rw * 3.2));
            profile = 0.55 * line + 0.45 * soft * (1.0 - 0.5 * g.tint.z);
        }
        lift = mix(0.30, 0.48, smoothstep(0.08, 0.65, luma(c)));
        if (g.rim > 0.0 && (profile > 0.001 || (g.inner_glow > 0.0 && depth < 14.0 * G.ppp))) {
            let halo = exp(-depth / max(2.0 * G.ppp, 0.8)) * min(g.inner_glow * 2.4, 0.6) * smoothstep(0.0, 0.5, far);
            let dir = select(pow(far, 1.2), (1.0 - 0.9 * g.dark_edge) * pow(near, 1.6), facing > 0.0);
            let key = g.rim_base + (1.0 - g.rim_base) * min(dir, 1.0);
            let rim_rgb = mix(c, vec3f(1.0), lift);
            let rim_a = clamp(g.rim * (key * profile + dir * halo), 0.0, 1.0) * op;
            c = mix(c, rim_rgb, rim_a);
        }
    }

    c = mix(c, vec3f(1.0), g.brightness * op);
    if (g.glow > 0.001) {
        let q = (p - g.glow_pos) / max(g.glow_radius, 1.0);
        let w = g.glow * exp(-dot(q, q) * 1.6);
        let press = w * mix(0.42, 0.30, g.tint.z);
        let catch_light = w * profile * 0.35 * lift;
        c = mix(c, vec3f(1.0), clamp(press + catch_light, 0.0, 0.62) * op);
    }

    let fade = smoothstep(0.0, 0.25, op);
    let a = cov * fade * m;
    return vec4f(clamp(c, vec3f(0.0), vec3f(1.0)) * a, a);
}

// Backdrop-independent glass (opaque knobs and pure shadow+rim overlays at rest).
@fragment
fn fs_plain(in: VOut) -> @location(0) vec4f {
    let g = glasses[in.i];
    let p = in.p;
    let f = field(g.shape_start, g.shape_count, g.fuse, p);
    let d = f.d;
    let n = f.n;
    let cov = edge_aa(d);

    var under_a = 0.0;
    if (cov < 1.0 && g.shadow > 0.001) {
        let ds = field_d(g.shape_start, g.shape_count, g.fuse, p - vec2f(0.0, g.shadow_y));
        let soft = 1.0 / (1.0 + exp(ds / (g.shadow_radius * 0.38)));
        let contact = exp(-max(d, 0.0) / (1.2 * G.ppp)) * min(g.dark_edge, 0.3) * 0.30;
        under_a = clamp(g.shadow * soft + contact * g.opacity, 0.0, 1.0);
    }

    var out = vec4f(0.0, 0.0, 0.0, under_a);
    if (cov > 0.0) {
        let depth = max(-d, 0.0);
        let sd = -d;
        let op = g.opacity;
        let facing = dot(n, in.light);
        let near = max(facing, 0.0);
        let far = max(-facing, 0.0);

        let band_w = max(min(g.inner_height * 0.55, f.half * 0.5), 2.0 * G.ppp);
        let band = 1.0 - smoothstep(0.0, band_w, depth);
        let band_a = band * band * mix(0.05, 0.0, g.tint.z) * op;

        let rw = max(g.rim_width, 0.9);
        let line = gauss((sd - rw * 0.55) / (rw * 0.68));
        let soft = exp(-max(sd, 0.0) / (rw * 3.2));
        let profile = 0.55 * line + 0.45 * soft * (1.0 - 0.5 * g.tint.z);
        let halo = exp(-depth / max(2.0 * G.ppp, 0.8)) * min(g.inner_glow * 2.4, 0.6) * smoothstep(0.0, 0.5, far);
        let dir = (1.0 - 0.9 * g.dark_edge) * pow(near, 1.6) + pow(far, 1.2);
        let key = g.rim_base + (1.0 - g.rim_base) * min(dir, 1.0);
        let rim_a = clamp(g.rim * (key * profile + dir * halo), 0.0, 1.0) * op;

        if (f.tint.a > 0.5) {
            var c = f.tint.rgb;
            let body = max(min(f.half * 0.95, 34.0 * G.ppp), 1.0);
            let e = 1.0 - smoothstep(0.0, body, depth);
            c = c * (1.0 - g.inner_shadow * e * e * near * op);
            c = mix(c, vec3f(1.0), g.inner_glow * e * e * far * op);
            let toward = mix(vec3f(0.0), vec3f(1.0), g.tint.z);
            c = mix(c, toward, band_a);
            let lift = mix(0.30, 0.48, smoothstep(0.08, 0.65, luma(c)));
            c = mix(c, vec3f(1.0), rim_a * lift);
            c = mix(c, vec3f(1.0), g.brightness * op);
            if (g.glow > 0.001) {
                let q = (p - g.glow_pos) / max(g.glow_radius, 1.0);
                let w = g.glow * exp(-dot(q, q) * 1.6);
                let press = w * mix(0.42, 0.30, g.tint.z);
                let catch_light = w * profile * 0.35 * lift;
                c = mix(c, vec3f(1.0), clamp(press + catch_light, 0.0, 0.62) * op);
            }
            let a = cov * smoothstep(0.0, 0.25, op);
            out = vec4f(clamp(c, vec3f(0.0), vec3f(1.0)) * a, a + under_a * (1.0 - a));
        } else {
            let lift = mix(0.30, 0.48, smoothstep(0.08, 0.65, mix(1.0, 0.42, g.tint.z)));
            var white_a = rim_a * lift;
            white_a = 1.0 - (1.0 - white_a) * (1.0 - g.brightness * op);
            if (g.glow > 0.001) {
                let q = (p - g.glow_pos) / max(g.glow_radius, 1.0);
                let w = g.glow * exp(-dot(q, q) * 1.6);
                let press = w * mix(0.42, 0.30, g.tint.z);
                let catch_light = w * profile * 0.35 * lift;
                let ga = clamp(press + catch_light, 0.0, 0.62) * op;
                white_a = 1.0 - (1.0 - white_a) * (1.0 - ga);
            }
            let src_a = 1.0 - (1.0 - band_a) * (1.0 - white_a);
            out = vec4f(vec3f(white_a) * cov, src_a * cov + under_a * (1.0 - cov));
        }
    }
    return out * mask_coverage(g.mask, p) * clip_coverage(g.clip, p);
}
