# GPU measurements

[Issue #2](https://github.com/MasterKPG/rust-glass/issues/2) asks how much the mip chain costs relative to the glass passes on an integrated GPU. The showcase can now measure both on adapters that support timestamp queries.

## Reproduce

Run from the repository root in PowerShell. Use the same build, adapter, power settings and resolution for both runs. Avoid other GPU workloads.

```powershell
cargo run --release -p showcase --bin showcase -- --bench target/full.tsv --quality full
$env:RUST_GLASS_PROFILE = "1"
cargo run --release -p showcase --bin showcase -- --bench target/profile.tsv --quality full
Remove-Item Env:RUST_GLASS_PROFILE
```

The benchmark uses a 1770 × 1170 render target and forces full redraws for the page timings. Each page has four warmup frames and three rounds of 15 frames. The existing `page_ms` metric keeps the fastest round median. The two optional stage metrics use the median of all 45 samples. Extra timestamps have a cost, so use an unprofiled run for comparing revisions.

- `blurred_px` counts destination pixels across the mip levels, including repeated work in different passes.
- `blur_ms` measures each chain from the start of its first downsample pass through the end of its last. It excludes the sharp texture copy and the probe compute pass.
- `glass_scene_ms` includes the half-resolution interiors and all rendering in scene passes containing glass, including any text and other shapes in those passes. It is an upper bound for glass shading alone.
- The initial scene, presentation, copies and probes also take time. Stage medians do not sum to the frame time. Without timestamp support the two stage fields are absent.

The renderer still requires a compatible wgpu adapter. There is no separate CPU rasterizer. For limited hardware, request `Quality::Low` on the context or use the window default `Quality::Auto` for timestamp-based adaptation. The browser offer in [issue #1](https://github.com/MasterKPG/rust-glass/issues/1) does not include a patch to validate.

## Local results before the gallery and rim reflection changes

Windows, AMD Radeon(TM) Graphics, Vulkan, release build against commit `92ca11a`. Two runs per revision and quality setting, reversing the order on the second run. The built-in comparison keeps the faster time per page across both runs. These are averages over the eleven showcase pages.

| Quality | Original | Updated | GPU time change |
| --- | ---: | ---: | ---: |
| Full | 3.70 ms | 3.53 ms | -4.7% |
| Low | 2.98 ms | 3.00 ms | +0.7% |

Both passed the repository frame budget. Low quality showed no consistent gain. In a separate profiled full-quality run, the average page spent 0.438 ms on mip reduction and 1.418 ms on glass-bearing scene passes. The pages differ in both layout and content, so this does not isolate the effect of glass area.

Of 33 full-quality PNG captures, 28 matched byte for byte. The material lab displays changing timings. Three interaction captures differed by at most one channel level, and the dragged tab lens had a localized edge difference.
