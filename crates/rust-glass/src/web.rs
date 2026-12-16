//! WebGPU host for browser tabs and embedded WebViews.
//!
//! Use [`run`] for a page with a `<canvas id="rust-glass">`, or await
//! [`mount`] to embed an app in a particular canvas. Size the canvas with
//! CSS. Its backing resolution follows the display, including browser zoom.

use std::rc::Rc;

use serde::{Serialize, Serializer};
use wasm_bindgen::prelude::*;
use web_sys::HtmlCanvasElement;
use web_time::Instant;

use crate::accessibility::{Action, Node};
use crate::app::{App, Display, FrameInfo, FrameTimes, Options, Peaks, run_ui, smooth};
use crate::context::{Context, Cursor, HostCommand, Id, Waker};
use crate::geometry::{Rect, vec2};
use crate::gpu::Gpu;
use crate::input::{Event, Key, Modifiers};

#[wasm_bindgen(module = "/src/web.js")]
extern "C" {
    /// An embedded app. The DOM keeps it alive until [`WebHandle::destroy`]
    /// or [`HostCommand::Close`] removes it.
    #[derive(Clone)]
    pub type WebHandle;

    #[wasm_bindgen(constructor)]
    fn new(canvas: &HtmlCanvasElement, title: &str, width: f32, height: f32, limit: u32) -> WebHandle;

    #[wasm_bindgen(method)]
    fn start(this: &WebHandle, host: BrowserHost, visible: bool);

    /// Schedule a frame. Several calls before the next refresh are combined.
    #[wasm_bindgen(method)]
    pub fn wake(this: &WebHandle);

    /// Cancel pending frames, detach DOM listeners and release the app and GPU.
    #[wasm_bindgen(method)]
    pub fn destroy(this: &WebHandle);

    #[wasm_bindgen(js_name = reportError)]
    fn report_error(canvas: &HtmlCanvasElement, message: &str);
}

/// Start on `#rust-glass`. Returns once initialization has been scheduled.
/// The canvas emits `rust-glass-ready` after the first frame and
/// `rust-glass-error` with a message if initialization fails.
///
/// # Errors
///
/// Returns an error if the page has no matching canvas. Use [`mount`] to
/// await GPU initialization and handle errors directly.
pub fn run(options: Options, app: impl App + 'static) -> Result<(), String> {
    let canvas = web_sys::window()
        .and_then(|w| w.document())
        .and_then(|d| d.get_element_by_id("rust-glass"))
        .and_then(|e| e.dyn_into::<HtmlCanvasElement>().ok())
        .ok_or("missing <canvas id=\"rust-glass\">")?;
    wasm_bindgen_futures::spawn_local(async move {
        if let Err(message) = mount(canvas.clone(), options, app).await {
            report_error(&canvas, &message);
        }
    });
    Ok(())
}

/// Attach an app to a CSS-sized canvas. Each canvas has independent input,
/// animations, fonts, theme and renderer. Call [`WebHandle::destroy`] before
/// removing a canvas from a single-page app.
///
/// # Errors
///
/// Returns an error if the WebView does not expose WebGPU, the canvas is
/// already using a different context, or GPU initialization fails.
pub async fn mount(
    canvas: HtmlCanvasElement,
    options: Options,
    mut app: impl App + 'static,
) -> Result<WebHandle, String> {
    console_error_panic_hook::set_once();
    if canvas.get_context("webgpu").ok().flatten().is_none() {
        return Err(
            "WebGPU unavailable. Use HTTPS or localhost and a WebGPU-enabled browser or WebView.".into()
        );
    }
    let instance = Gpu::instance();
    let surface =
        instance.create_surface(wgpu::SurfaceTarget::Canvas(canvas.clone())).map_err(|e| e.to_string())?;
    let gpu = Gpu::request(instance, Some(&surface), options.low_power).await?;
    let limit = gpu.device.limits().max_texture_dimension_2d;
    let validation = gpu.device.push_error_scope(wgpu::ErrorFilter::Validation);
    let display = Display::new(
        gpu,
        surface,
        canvas.width().clamp(1, limit),
        canvas.height().clamp(1, limit),
        options.vsync,
    )?;
    if let Some(error) = validation.pop().await {
        return Err(format!("WebGPU renderer initialization failed: {error}"));
    }
    let (w, h) = options.min_size;
    let handle = WebHandle::new(&canvas, &options.title, w, h, limit);
    let wake = handle.clone();
    let mut ctx = Context::new();
    ctx.set_waker(Waker(Rc::new(move || wake.wake())));
    ctx.set_accessibility(true);
    app.setup(&mut ctx);
    let host = BrowserHost {
        app: Box::new(app),
        ctx,
        display,
        start: Instant::now(),
        last: None,
        peaks: Peaks::default(),
        info: FrameInfo::default(),
        events: Vec::new(),
        nodes: Vec::new(),
    };
    handle.start(host, options.visible);
    Ok(handle)
}

// JavaScript numbers cannot round-trip a 64-bit widget id.
pub(crate) fn serialize_id<S: Serializer>(id: &Id, serializer: S) -> Result<S::Ok, S::Error> {
    serializer.collect_str(&id.0)
}

#[derive(Serialize)]
struct Frame<'a> {
    cursor: &'static str,
    focus: Option<String>,
    ime: Option<Rect>,
    selection: Option<(usize, usize)>,
    nodes: Option<&'a [Node]>,
    commands: &'a [HostCommand],
    repaint: bool,
    delay: Option<f64>,
}

// Owned by WebHandle. DOM changes happen *after* frame returns, so synchronous
// focus and clipboard events cannot re-enter a mutable borrow of the host.
#[wasm_bindgen]
struct BrowserHost {
    app: Box<dyn App>,
    ctx: Context,
    display: Display,
    start: Instant,
    last: Option<Instant>,
    peaks: Peaks,
    info: FrameInfo,
    events: Vec<Event>,
    nodes: Vec<Node>,
}

#[wasm_bindgen]
impl BrowserHost {
    pub fn touch_axes(&self, x: f32, y: f32) -> u8 {
        self.ctx.touch_scroll_axes(vec2(x, y))
    }

    pub fn input(&mut self, kind: &str, x: f32, y: f32, text: &str, mods: u8) {
        if mods != u8::MAX {
            self.events.push(Event::Modifiers(Modifiers {
                shift: mods & 1 != 0,
                ctrl: mods & 2 != 0,
                alt: mods & 4 != 0,
                command: mods & 8 != 0,
            }));
        }
        let event = match kind {
            "move" => Event::PointerMoved(vec2(x, y)),
            "leave" => Event::PointerLeft,
            "down" => Event::PointerDown,
            "up" => Event::PointerUp,
            "secondary" => Event::SecondaryDown,
            "scroll" => Event::Scroll(vec2(x, y)),
            "focus" => Event::Focus(x != 0.0),
            "paste" => Event::Paste(text.into()),
            "text" => Event::Text(text.into()),
            "preedit" => Event::Preedit(text.into(), None),
            "key" => Event::Key(match text {
                "Enter" => Key::Enter,
                "Escape" => Key::Escape,
                "Tab" => Key::Tab,
                " " => Key::Space,
                "Backspace" => Key::Backspace,
                "Delete" => Key::Delete,
                "ArrowLeft" => Key::Left,
                "ArrowRight" => Key::Right,
                "ArrowUp" => Key::Up,
                "ArrowDown" => Key::Down,
                "Home" => Key::Home,
                "End" => Key::End,
                "PageUp" => Key::PageUp,
                "PageDown" => Key::PageDown,
                s if s.chars().count() == 1 => Key::Char(s.chars().next().unwrap().to_ascii_lowercase()),
                _ => return,
            }),
            _ => return,
        };
        self.events.push(event);
    }

    pub fn access(&mut self, id: &str, action: &str, value: &str) {
        let Ok(id) = id.parse() else { return };
        let action = match action {
            "focus" => Action::Focus,
            "click" => Action::Click,
            "value" => Action::SetValue(value.into()),
            "number" => match value.parse() {
                Ok(v) => Action::SetNumber(v),
                Err(_) => return,
            },
            _ => return,
        };
        self.events.push(Event::Access(Id(id), action));
    }

    pub fn file(&mut self, name: &str, bytes: &[u8]) {
        self.app.file_dropped_bytes(&mut self.ctx, name, bytes);
    }

    pub fn pending(&self) -> bool {
        self.display.renderer.stats_pending()
    }

    pub fn frame(&mut self, width: u32, height: u32, ppp: f32, dirty: bool) -> Option<String> {
        let changed = self.ctx.apply_stats(self.display.renderer.poll_stats());
        if !dirty && !changed {
            return None;
        }
        self.display.resize(width, height);
        let now = Instant::now();
        let time = (now - self.start).as_secs_f64();
        let mut interval = 0.0;
        if let Some(last) = self.last {
            interval = (now - last).as_secs_f32() * 1000.0;
            self.info.interval_ms = smooth(self.info.interval_ms, interval);
        }
        let size = vec2(width as f32, height as f32) / ppp;
        run_ui(&mut self.ctx, &mut *self.app, &self.info, size, ppp, time, &self.events);
        self.events.clear();
        let ui_ms = now.elapsed().as_secs_f32() * 1000.0;
        self.display.upload(&mut self.ctx);
        let enc = Instant::now();
        let frame = self.display.acquire();
        let repaint = frame.is_none() || self.ctx.wants_repaint();
        if let Some(frame) = frame {
            self.display.present(&self.ctx, frame, || {});
        }
        let encode_ms = enc.elapsed().as_secs_f32() * 1000.0;
        self.info.ui_ms = smooth(self.info.ui_ms, ui_ms);
        self.info.encode_ms = smooth(self.info.encode_ms, encode_ms);
        self.info.gpu = self.display.renderer.frame_stats;
        self.info.last =
            FrameTimes { ui_ms, encode_ms, gpu_ms: self.info.gpu.gpu_ms_last, interval_ms: interval };
        self.info.peak = self.peaks.add(time, self.info.last);
        self.last = repaint.then_some(now);

        let nodes = self.ctx.access_nodes();
        let changed = self.nodes != nodes;
        if changed {
            self.nodes = nodes.to_vec();
        }
        let output = Frame {
            cursor: match self.ctx.cursor {
                Cursor::Default => "default",
                Cursor::Pointer => "pointer",
                Cursor::Text => "text",
                Cursor::Grab => "grab",
                Cursor::ResizeHorizontal => "ew-resize",
                Cursor::NotAllowed => "not-allowed",
            },
            focus: self.ctx.focus.map(|id| id.0.to_string()),
            ime: self.ctx.ime_area,
            selection: self.ctx.selection,
            nodes: changed.then_some(nodes),
            commands: &self.ctx.host_commands,
            repaint,
            delay: self.ctx.repaint_deadline().map(|at| (at - self.start.elapsed().as_secs_f64()) * 1000.0),
        };
        let json = serde_json::to_string(&output).expect("serializable frame state");
        self.ctx.host_commands.clear();
        Some(json)
    }
}
