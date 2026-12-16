# Rust Glass in a browser or WebView

## Run the examples

Use a browser with WebGPU enabled. From the repository root, install the WebAssembly target and a matching copy of the wasm-bindgen CLI. The version below matches the current `Cargo.lock`.

```sh
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --version 0.2.130 --locked
python scripts/web.py --serve
```

| Example | Local address |
| --- | --- |
| German gallery | [All six pages](http://127.0.0.1:8080/) |
| Compact layout | [Timer, mixer, checklist](http://127.0.0.1:8080/#compact) |
| Showcase | [Widgets and material lab](http://127.0.0.1:8080/?app=showcase) |

Pass `--port 9000` to change the port. Omit `--serve` for a static build. Copy all of `target/web`, including the generated `snippets` directories and font licenses, to your server or app bundle. The examples make no external requests. They keep state until the page is reloaded.

## Embed your own Rust app

Keep the same `App`, `setup`, `update` and `run(options, app)` as on desktop. For example, the [README app](README.md#example) works on both targets. Build the binary and generate ES modules. Replace `hello` with your binary name. For another project, use the CLI version that matches its lockfile.

```sh
cargo build --release --target wasm32-unknown-unknown --bin hello
wasm-bindgen --target web --out-dir site target/wasm32-unknown-unknown/release/hello.wasm
```

Create `site/index.html` alongside `hello.js`. Host the directory over HTTPS or loopback HTTP. Serve the Wasm file as `application/wasm` and JS as a JavaScript module. Opening the file directly from disk can block module loading.

```html
<!doctype html>
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Hello</title>
<style>
  body { margin: 0 }
  canvas { display: block; width: 100%; height: 100dvh }
</style>
<canvas id="rust-glass" aria-label="Hello"></canvas>
<script type="module">
  import init from "./hello.js";
  const canvas = document.querySelector("canvas");
  canvas.addEventListener("rust-glass-error", e => {
    canvas.replaceWith(document.createTextNode(e.detail));
  });
  await init();
</script>
```

The browser starts GPU setup asynchronously. `run` returns after scheduling it. The canvas emits `rust-glass-ready` after the first frame and `rust-glass-error` on initialization failure. For a single-page app, save the handle from the ready event's `detail` and call `handle.destroy()` before removing the canvas. Install the listeners before `init()`.

For a specific canvas or multiple independent instances, await `rust_glass::web::mount(canvas, options, app)` on the browser main thread. It takes a `web_sys::HtmlCanvasElement` and returns a `Result<WebHandle, String>`. Mount once per canvas. Call `WebHandle::destroy()` to remove listeners, cancel timers and free GPU resources. Use `Context::waker()` to redraw when an async task completes.

## WebView2 with local files

After `EnsureCoreWebView2Async()`, map the absolute path of the bundled web directory to an HTTPS origin. This keeps local content available offline. The following C# uses `Microsoft.Web.WebView2.Core`.

```csharp
var core = webView.CoreWebView2;
core.SetVirtualHostNameToFolderMapping(
    "glass.example",
    Path.GetFullPath("target/web"),
    CoreWebView2HostResourceAccessKind.DenyCors);
core.Navigate("https://glass.example/index.html");
```

Other WebViews need a secure context, WebAssembly, JavaScript modules, a working WebGPU adapter and a WebGPU canvas. Some mobile runtimes disable WebGPU even when the standalone browser supports it. The renderer uses storage buffers and compute shaders for adaptive glass. A WebGL-only host cannot run these passes. The examples show an error if GPU setup fails.

## Appearance, input and platform differences

- CSS sets the canvas size. Give it explicit dimensions independent of the canvas bitmap and put borders or padding on a wrapper. The backing buffer follows device pixel ratio and browser zoom. Below `Options::min_size` the host scales the layout to keep controls reachable. Choose a smaller minimum for responsive layouts.
- The same renderer handles refraction, blur, dispersion, adaptive contrast, shadows, animation and damage tracking. Only content drawn into the Rust Glass scene can be refracted. Use `Context::add_image` to put an image behind glass. Adjust the reflected edge with `Material::rim`, `rim_width` and `rim_base`. Use `Quality::Full` for a fixed quality level. Automatic adjustment uses GPU timestamps when available.
- Browsers restrict installed font access. The library bundles [Inter](crates/rust-glass/fonts/Inter-OFL.txt) and [JetBrains Mono](crates/rust-glass/fonts/JetBrainsMono-OFL.txt) from Google Fonts under OFL 1.1. Include their license files when distributing the Wasm module. The showcase also includes small [Noto subsets](examples/showcase/web/fonts) for its multilingual sample. Load fonts for your own scripts in `setup` using `ctx.text.add_font(include_bytes!("MyFont.ttf").to_vec())`. Set `ctx.text.sans` or `ctx.text.mono` to the family name. For matching text across platforms, bundle and select the same fonts on both.
- Pointer capture supports dragging, touch and pen. Wheel events and swipes within scroll areas feed the Rust scroll model. Transparent DOM controls mirror the accessibility nodes and handle keyboard focus, composition, copy, cut and paste. The browser controls clipboard permissions, mobile keyboards, reserved shortcuts and popup policies.
- For dropped files implement `App::file_dropped_bytes(ctx, name, bytes)` on the web. The desktop callback receives a filesystem path. The [showcase](examples/showcase/src/main.rs) accepts PNG and JPEG on both.
- The embedding page owns the document title, window decorations, icon, visibility of the surrounding window and refresh scheduling. Hide, show and close commands apply to the canvas app. Native handles, desktop close interception, headless PNG capture, file traces and command-line benchmarks stay on desktop. Guard code that uses `winit` or `headless` with `#[cfg(not(target_arch = "wasm32"))]`.

## Verify

With the demo server running, Chrome installed and the Node package `playwright` available, run `node scripts/test-web.cjs`. For another port pass the local URL as the first argument. The test drives navigation, touch, slider movement, resizing, text composition, file drops and disposal. Run `cargo test --workspace --locked -- --include-ignored` with a graphics adapter to include native GPU tests for the tinted rim and gallery.
