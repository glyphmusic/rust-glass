// Measures what is behind each glass element: mean luminance and contrast.
// The CPU reads the result a frame or two later and adapts tint, shadow and
// label color. One workgroup per element.

struct Probe {
    rect: vec4f,    // pixels
};

struct Stat {
    mean: f32,
    dev: f32,
};

struct Info {
    tex_size: vec2f,
    size: vec2f,
    first: u32,
    pad0: u32,
    pad1: u32,
    pad2: u32,
};

@group(0) @binding(0) var<storage, read> probes: array<Probe>;
@group(0) @binding(1) var<storage, read_write> stats: array<Stat>;
@group(0) @binding(2) var backdrop: texture_2d<f32>;
@group(0) @binding(3) var samp: sampler;
@group(0) @binding(4) var<uniform> info: Info;

const N: u32 = 8u;
var<workgroup> sm: array<f32, 64>;
var<workgroup> sm2: array<f32, 64>;

@compute @workgroup_size(8, 8)
fn main(
    @builtin(workgroup_id) id: vec3u,
    @builtin(local_invocation_id) lid: vec3u,
    @builtin(local_invocation_index) lidx: u32,
) {
    let i = info.first + id.x;
    let r = probes[i].rect;
    let size = max(r.zw - r.xy, vec2f(1.0));
    let lod = clamp(log2(max(size.x, size.y) / f32(N)), 0.0, 4.0);
    let t = (vec2f(f32(lid.x), f32(lid.y)) + 0.5) / f32(N);
    let p = clamp(mix(r.xy, r.zw, t), vec2f(0.5), info.size - 0.5);
    let c = textureSampleLevel(backdrop, samp, p / info.tex_size, lod).rgb;
    let l = dot(c, vec3f(0.299, 0.587, 0.114));
    sm[lidx] = l;
    sm2[lidx] = l * l;
    workgroupBarrier();
    for (var s = 32u; s > 0u; s >>= 1u) {
        if (lidx < s) {
            sm[lidx] += sm[lidx + s];
            sm2[lidx] += sm2[lidx + s];
        }
        workgroupBarrier();
    }
    if (lidx == 0u) {
        let m = sm[0] / 64.0;
        stats[i] = Stat(m, sqrt(max(sm2[0] / 64.0 - m * m, 0.0)));
    }
}
