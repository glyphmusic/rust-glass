//! Interactive glass gallery with a compact three-page mode.
#[path = "../art.rs"]
mod art;
#[path = "templates/gallery.rs"]
mod gallery;
#[cfg(not(target_arch = "wasm32"))]
use rust_glass::headless::Headless;
use rust_glass::prelude::*;
use std::time::Duration;

// Keep a single transition per readout. During a fast drag the next
// transition picks up the latest value without queueing every intermediate one.
#[derive(Clone, Copy)]
struct Roll {
    from: u32,
    to: u32,
    start: f64,
}

fn elevator(ui: &mut Ui, id: Id, value: u32, bounds: Rect, style: &TextStyle, color: Color, clock: bool) {
    let now = ui.ctx.time;
    let duration = if clock { 0.19 } else { 0.105 };
    let mut roll = ui.ctx.try_get::<Roll>(id).unwrap_or(Roll { from: value, to: value, start: now });
    if ui.ctx.theme.reduce_motion {
        roll.from = value;
        roll.to = value;
    } else if roll.from == roll.to || now - roll.start >= duration {
        roll = Roll { from: roll.to, to: value, start: now };
    }
    ui.ctx.set(id, roll);
    if roll.from != roll.to {
        ui.ctx.request_repaint();
    }
    let t = ((now - roll.start) / duration).clamp(0.0, 1.0) as f32;
    let eased = t * t * (3.0 - 2.0 * t);
    let direction = if roll.to > roll.from { -1.0 } else { 1.0 };
    let format_value =
        |v: u32| if clock { format!("{:02}:{:02}", v / 60, v % 60) } else { format!("{v:>3}") };
    let old = format_value(roll.from);
    let new = format_value(roll.to);
    let digit = ui.layout_text("0", style).size;
    let colon = if clock { ui.layout_text(":", style).size.x } else { 0.0 };
    let width = if clock { 4.0 * digit.x + colon } else { 3.0 * digit.x };
    let mut x = if clock { bounds.center().x - width * 0.5 } else { bounds.max.x - width };
    for (a, b) in old.chars().zip(new.chars()) {
        let w = if b == ':' { colon } else { digit.x };
        let center = vec2(x + w * 0.5, bounds.center().y);
        let slot = Rect::from_center_size(center, vec2(w + 1.0, digit.y));
        // Swap at peak motion blur. Drawing both glyphs in the same slot
        // makes short rolls look like a double exposure.
        let (ch, offset) = if a == b {
            (b, 0.0)
        } else if t < 0.5 {
            (a, eased)
        } else {
            (b, eased - 1.0)
        };
        if ch != ' ' {
            let layout = ui.layout_text(ch.encode_utf8(&mut [0; 4]), style);
            let mut p = ui.painter();
            p.clip = p.clip.intersect(slot);
            let motion = 2.0 * offset.abs();
            let radius = style.size * 0.08 * motion;
            let pos = center - layout.size * 0.5 + vec2(0.0, direction * offset * style.size * 0.22);
            p.text_motion(pos, &layout, color.fade(1.0 - 0.6 * motion * motion), radius);
        }
        x += w;
    }
}

struct Studio {
    page: usize,
    timer: Timer,
    mix: [f32; 3],
    packed: [bool; 5],
}

impl Default for Studio {
    fn default() -> Self {
        Self {
            page: 0,
            timer: Timer::default(),
            mix: [0.78, 0.42, 0.25],
            packed: [true, true, false, false, false],
        }
    }
}

struct Timer {
    remaining: f64,
    deadline: Option<f64>,
}

impl Default for Timer {
    fn default() -> Self {
        Self { remaining: 1500.0, deadline: None }
    }
}

impl Timer {
    fn tick(&mut self, now: f64) {
        if let Some(end) = self.deadline {
            self.remaining = (end - now).max(0.0);
            if self.remaining == 0.0 {
                self.deadline = None;
            }
        }
    }

    fn show(&mut self, ui: &mut Ui) {
        ui.heading("Fokuszeit");
        let sec = self.remaining.ceil() as u32;
        let width = ui.available_width();
        let dial = ui.allocate(vec2(width, 188.0));
        let c = dial.center();
        let style = TextStyle::new(44.0).weight(Weight::Semibold);
        let active = Color::hex(0x006962).lerp(Color::hex(0x87f5ed), ui.surface.darkness());
        let inactive = ui.surface.strong_fill_color();
        let mut p = ui.painter();
        for i in 0..60 {
            let a = i as f32 * std::f32::consts::TAU / 60.0;
            let v = vec2(a.sin(), -a.cos());
            let color = if (i as f64) < self.remaining / 25.0 { active } else { inactive };
            p.line(c + v * (if i % 5 == 0 { 72.0 } else { 78.0 }), c + v * 86.0, 3.0, color);
        }
        elevator(ui, Id::new("clock"), sec, dial, &style, ui.surface.text_color(), true);
        ui.horizontal(|ui| {
            let label = if self.deadline.is_some() {
                "Pause"
            } else if sec == 1500 || sec == 0 {
                "Start"
            } else {
                "Weiter"
            };
            if ui.add(Button::new(label).prominent().width(width * 0.46)).clicked()
                && self.deadline.take().is_none()
            {
                if sec == 0 {
                    *self = Self::default();
                }
                self.deadline = Some(ui.ctx.time + self.remaining);
            }
            if ui.add(Button::new("Zurücksetzen").width(width * 0.49)).clicked() {
                *self = Self::default();
            }
        });
        if self.deadline.is_some() {
            ui.ctx
                .request_repaint_after(Duration::from_secs_f64(self.remaining - self.remaining.ceil() + 1.0));
        } else if sec == 0 {
            ui.label("Geschafft! Zeit für eine Pause.");
        }
    }
}

fn mixer(ui: &mut Ui, mix: &mut [f32; 3]) {
    ui.heading("Studiomix");
    let width = ui.available_width();
    let dark = ui.surface.darkness();
    let peach = Color::hex(0xa04512).lerp(Color::hex(0xffbf95), dark);
    let purple = Color::hex(0x822a99).lerp(Color::hex(0xe895ff), dark);
    let band = ui.allocate(vec2(width, 62.0));
    let mut p = ui.painter();
    for i in 0..64 {
        let x = (i as f32 + 0.5) / 64.0;
        let amplitude =
            mix.iter().enumerate().map(|(j, gain)| gain * (x * [25.0, 57.0, 139.0][j]).sin()).sum::<f32>();
        let h = (amplitude.abs() * 15.0).clamp(1.0, 30.0);
        let c = vec2(band.min.x + width * x, band.center().y);
        p.line(c - vec2(0.0, h), c + vec2(0.0, h), 3.0, peach.lerp(purple, x));
    }
    for (name, value) in ["Stimme", "Musik", "Raum"].into_iter().zip(mix) {
        ui.horizontal(|ui| {
            ui.spacing = 4.0;
            ui.strong(name);
            let style = TextStyle::new(ui.ctx.theme.body_size).weight(Weight::Semibold);
            let size = ui.layout_text("000", &style).size;
            let bounds = ui.allocate(size);
            elevator(
                ui,
                Id::new(("mix", name)),
                (*value * 100.0).round() as u32,
                bounds,
                &style,
                ui.surface.text_color(),
                false,
            );
            ui.strong("%");
        });
        ui.add(Slider::new(value, 0.0..=1.0).width(width).tint(peach));
    }
}

fn packing(ui: &mut Ui, packed: &mut [bool; 5]) {
    ui.heading("Tagestour");
    let count = packed.iter().filter(|v| **v).count();
    ui.horizontal(|ui| {
        ui.spacing = 4.0;
        let style = TextStyle::new(ui.ctx.theme.body_size);
        let size = ui.layout_text("0", &style).size;
        let bounds = ui.allocate(size);
        elevator(
            ui,
            Id::new("packed-count"),
            count as u32,
            bounds,
            &style,
            ui.surface.secondary_color(),
            false,
        );
        ui.secondary("von 5 eingepackt");
    });
    let bar = ui.allocate(vec2(ui.available_width(), 6.0));
    let progress = ui
        .ctx
        .animate(Id::new("packed-progress"), count as f32 / packed.len() as f32, Tuning::new(0.42, 1.0))
        .clamp(0.0, 1.0);
    let track = ui.surface.strong_fill_color();
    let fill = Color::hex(0x126b40).lerp(Color::hex(0xbaffd1), ui.surface.darkness());
    let mut p = ui.painter();
    p.fill(bar, 3.0, track);
    if progress > 0.0 {
        p.fill(Rect::from_min_size(bar.min, vec2(bar.width() * progress, 6.0)), 3.0, fill);
    }
    for (label, checked) in ["Trinkflasche", "Wanderkarte", "Regenjacke", "Proviant", "Stirnlampe"]
        .into_iter()
        .zip(packed.iter_mut())
    {
        ui.add(Checkbox::new(checked, label));
    }
    if ui.add(Button::new("Liste leeren")).clicked() {
        packed.fill(false);
    }
}

impl App for Studio {
    fn update(&mut self, ctx: &mut Context, _: &FrameInfo) {
        self.timer.tick(ctx.time);
        ctx.theme.dark = true;
        ctx.theme.accent = Color::hex(0x3775de);
        let screen = ctx.screen;
        let c = screen.center();
        let (sky, horizon, glow) =
            [(0x132551, 0x468dbe, 0x87f5ed), (0x2d194e, 0xb45388, 0xffbf95), (0x053643, 0x42a48f, 0xbaffd1)]
                [self.page];
        let mut p = ctx.background();
        p.gradient(screen, 0.0, Color::hex(sky), Color::hex(horizon), vec2(0.3, 1.0));
        let sun = c + vec2(screen.width() * 0.32, -116.0);
        p.gradient(
            Rect::from_center_size(sun, vec2(180.0, 180.0)),
            Corner::Capsule,
            Color::hex(glow),
            Color::hex(horizon),
            vec2(0.0, 1.0),
        );
        for i in 0..7 {
            let t = i as f32 / 6.0;
            let r = screen.width() * 0.86;
            let center = c + vec2((-0.47 + t * 0.9) * screen.width(), r - 55.0 + 240.0 * t);
            p.gradient(
                Rect::from_center_size(center, Vec2::splat(2.0 * r)),
                Corner::Capsule,
                Color::hex(glow).lerp(Color::hex(sky), t).fade(0.78),
                Color::hex(sky),
                vec2(0.24, 1.0),
            );
        }
        self.card(ctx, c);
    }
}

impl Studio {
    fn card(&mut self, ctx: &mut Context, c: Vec2) {
        let w = (ctx.screen.width() - 32.0).min(402.0);
        let card = Rect::from_center_size(c, vec2(w, 450.0));
        Panel::new("studio", card).padding(25.0).corner(36.0).show(ctx, |ui| {
            ui.add(
                Segmented::new(&mut self.page, &["Fokus", "Mix", "Packliste"]).width(ui.available_width()),
            );
            ui.space(13.0);
            match self.page {
                0 => self.timer.show(ui),
                1 => mixer(ui, &mut self.mix),
                _ => packing(ui, &mut self.packed),
            }
        });
    }
}

fn main() -> Result<(), String> {
    #[cfg(not(target_arch = "wasm32"))]
    let arg = std::env::args().nth(1);
    #[cfg(target_arch = "wasm32")]
    let arg = web_sys::window().and_then(|w| w.location().hash().ok()).filter(|s| s == "#compact");
    if arg.is_none() {
        return run(
            Options {
                title: "Rust Glass · Galerie".into(),
                size: (1100.0, 720.0),
                min_size: (820.0, 610.0),
                ..Default::default()
            },
            gallery::Gallery::default(),
        );
    }
    #[cfg(not(target_arch = "wasm32"))]
    if let Some(dir) = arg.filter(|a| a != "--compact") {
        let mut app = Studio::default();
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let mut host = Headless::new(900, 600, 1.0)?;
        for (page, name) in ["fokus", "mix", "packliste"].into_iter().enumerate() {
            app.page = page;
            host.settle(&mut app, 1.0);
            image::save_buffer(
                std::path::Path::new(&dir).join(format!("{name}.png")),
                &host.pixels(),
                900,
                600,
                image::ColorType::Rgba8,
            )
            .map_err(|e| e.to_string())?;
        }
        let mut gallery = gallery::Gallery::default();
        let mut host = Headless::new(1100, 720, 1.0)?;
        for (page, name) in ["labor", "platten", "kontrollzentrum"].into_iter().enumerate() {
            gallery.page = page;
            host.settle(&mut gallery, 1.0);
            image::save_buffer(
                std::path::Path::new(&dir).join(format!("{name}.png")),
                &host.pixels(),
                1100,
                720,
                image::ColorType::Rgba8,
            )
            .map_err(|e| e.to_string())?;
        }
        return Ok(());
    }
    run(
        Options {
            title: "Rust Glass · Vorlagen".into(),
            size: (900.0, 600.0),
            min_size: (370.0, 490.0),
            ..Default::default()
        },
        Studio::default(),
    )
}

#[cfg(all(test, not(target_arch = "wasm32")))]
mod tests {
    use super::*;
    #[test]
    fn timer_uses_elapsed_time_and_stops_at_zero() {
        let mut timer = Timer { deadline: Some(12.0), ..Timer::default() };
        timer.tick(9.5);
        assert_eq!(timer.remaining, 2.5);
        timer.tick(22.0);
        assert_eq!(timer.remaining, 0.0);
        assert!(timer.deadline.is_none());
    }

    #[test]
    #[ignore = "requires a graphics adapter"]
    fn mixer_sliders_reach_both_ends_while_held() {
        use rust_glass::input::Event;
        let mut host = Headless::new(900, 600, 1.0).unwrap();
        let mut app = Studio { page: 1, ..Studio::default() };
        host.settle(&mut app, 0.5);
        for (index, y) in [314.0, 384.0, 454.0].into_iter().enumerate() {
            for event in [Event::PointerMoved(vec2(450.0, y)), Event::PointerDown] {
                host.step(&mut app, 1.0 / 60.0, &[event]);
            }
            for (x, expected) in [(275.0, 0.0), (625.0, 1.0)] {
                host.step(&mut app, 1.0 / 60.0, &[Event::PointerMoved(vec2(x, y))]);
                host.settle(&mut app, 0.6);
                assert_eq!(app.mix[index], expected);
                if let Some(dir) = std::env::var_os("SLIDER_CAPTURES") {
                    let path = std::path::Path::new(&dir).join(format!("{index}-{expected}.png"));
                    image::save_buffer(path, &host.pixels(), 900, 600, image::ColorType::Rgba8).unwrap();
                }
            }
            host.step(&mut app, 1.0 / 60.0, &[Event::PointerMoved(vec2(450.0, y - 100.0))]);
            host.settle(&mut app, 0.5);
            if let Some(dir) = std::env::var_os("SLIDER_CAPTURES") {
                let path = std::path::Path::new(&dir).join(format!("{index}-vertical.png"));
                image::save_buffer(path, &host.pixels(), 900, 600, image::ColorType::Rgba8).unwrap();
            }
            host.step(&mut app, 1.0 / 60.0, &[Event::PointerUp]);
        }
    }

    #[test]
    #[ignore = "requires a graphics adapter"]
    fn controls_respond_to_pointer_input() {
        use rust_glass::input::Event;
        let mut host = Headless::new(900, 600, 1.0).unwrap();
        let mut app = Studio::default();
        host.settle(&mut app, 0.5);
        let mut click = |app: &mut Studio, x, y| {
            for event in [Event::PointerMoved(vec2(x, y)), Event::PointerDown, Event::PointerUp] {
                host.step(app, 1.0 / 60.0, &[event]);
            }
            host.settle(app, 0.4);
        };
        click(&mut app, 350.0, 414.0);
        assert!(app.timer.deadline.is_some());
        click(&mut app, 350.0, 414.0);
        assert!(app.timer.deadline.is_none());
        click(&mut app, 450.0, 116.0);
        assert_eq!(app.page, 1);
        click(&mut app, 350.0, 314.0);
        assert!(app.mix[0] < 0.5);
        click(&mut app, 560.0, 116.0);
        assert_eq!(app.page, 2);
        click(&mut app, 285.0, 331.0);
        assert!(app.packed[2]);
        click(&mut app, 315.0, 450.0);
        assert_eq!(app.packed, [false; 5]);
    }

    #[test]
    #[ignore = "requires a graphics adapter"]
    fn animated_numbers_and_progress_have_intermediate_frames() {
        let mut host = Headless::new(900, 600, 1.0).unwrap();
        let mut app = Studio::default();
        let dt = 1.0 / 60.0;
        for (page, name, frames) in [(0, "timer", 6), (2, "pack", 4)] {
            app.page = page;
            host.settle(&mut app, 0.8);
            let before = host.pixels();
            if page == 0 {
                app.timer.remaining = 1499.0;
            } else {
                app.packed[2] = true;
            }
            for _ in 0..frames {
                host.step(&mut app, dt, &[]);
            }
            let during = host.pixels();
            host.settle(&mut app, 1.0);
            let after = host.pixels();
            let region = |px: &[u8]| {
                let (x, y, w, h) = if page == 0 { (390, 265, 120, 56) } else { (274, 195, 14, 24) };
                (y..y + h)
                    .flat_map(|row| px[(row * 900 + x) * 4..(row * 900 + x + w) * 4].iter().copied())
                    .collect::<Vec<_>>()
            };
            assert!(region(&before) != region(&during) && region(&during) != region(&after));
            if page == 2 {
                let length = |px: &[u8]| (274..626).filter(|x| px[(230 * 900 + x) * 4 + 1] > 220).count();
                assert!(length(&before) < length(&during) && length(&during) < length(&after));
            }
            if let Some(dir) = std::env::var_os("SLIDER_CAPTURES") {
                image::save_buffer(
                    std::path::Path::new(&dir).join(format!("{name}.png")),
                    &during,
                    900,
                    600,
                    image::ColorType::Rgba8,
                )
                .unwrap();
            }
        }
    }

    #[test]
    #[ignore = "requires a graphics adapter"]
    fn segment_stays_close_to_the_track_during_vertical_drag() {
        use rust_glass::input::Event;
        let mut host = Headless::new(900, 600, 1.0).unwrap();
        let mut app = Studio::default();
        host.settle(&mut app, 0.5);
        let before = host.pixels();
        for event in [
            Event::PointerMoved(vec2(330.0, 117.0)),
            Event::PointerDown,
            Event::PointerMoved(vec2(330.0, 15.0)),
        ] {
            host.step(&mut app, 1.0 / 60.0, &[event]);
        }
        host.settle(&mut app, 0.6);
        let held = host.pixels();
        // The highlight should not reach the top padding, even at full pull.
        let changed = |y: usize| {
            (300..360)
                .filter(|x| {
                    let at = (y * 900 + x) * 4;
                    held[at].abs_diff(before[at]) > 25
                })
                .count()
        };
        assert!(changed(91) < 5);
        assert!(changed(98) > 20);
        assert_eq!(app.page, 0);
        if let Some(dir) = std::env::var_os("SLIDER_CAPTURES") {
            image::save_buffer(
                std::path::Path::new(&dir).join("segment.png"),
                &held,
                900,
                600,
                image::ColorType::Rgba8,
            )
            .unwrap();
        }
    }

    #[test]
    #[ignore = "requires a graphics adapter"]
    fn gallery_navigation_reaches_all_six_pages() {
        use rust_glass::input::Event;
        let mut host = Headless::new(1100, 720, 1.0).unwrap();
        let mut app = gallery::Gallery::default();
        host.settle(&mut app, 0.5);
        for page in [1, 2, 3, 4, 5, 0] {
            for event in [
                Event::PointerMoved(vec2(115.0, 124.0 + 40.0 * page as f32)),
                Event::PointerDown,
                Event::PointerUp,
            ] {
                host.step(&mut app, 1.0 / 60.0, &[event]);
            }
            assert_eq!(app.page, page);
        }
    }
}
