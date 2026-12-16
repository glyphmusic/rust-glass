use super::{Studio, art};
use rust_glass::prelude::*;

const NAV: [(Icon, &str); 6] = [
    (Icon::Drop, "Glaslabor"),
    (Icon::Music, "Plattensammlung"),
    (Icon::Sliders, "Kontrollzentrum"),
    (Icon::Moon, "Fokuszeit"),
    (Icon::Volume, "Studiomix"),
    (Icon::Check, "Packliste"),
];

pub struct Gallery {
    pub page: usize,
    studio: Studio,
    wallpaper: usize,
    background: Option<(usize, ImageId)>,
    covers: Vec<ImageId>,
    album: usize,
    liked: [bool; 6],
    lens: Vec2,
    shape: usize,
    bend: f32,
    blur: f32,
    tab: usize,
    glow: bool,
    grid: bool,
    accent: usize,
}

impl Default for Gallery {
    fn default() -> Self {
        Self {
            page: 0,
            studio: Studio::default(),
            wallpaper: 2,
            background: None,
            covers: Vec::new(),
            album: 0,
            liked: [false; 6],
            lens: Vec2::ZERO,
            shape: 0,
            bend: 0.78,
            blur: 0.035,
            tab: 0,
            glow: true,
            grid: true,
            accent: 0,
        }
    }
}

impl Gallery {
    fn backdrop(&mut self, ctx: &mut Context) {
        let wall = &art::WALLPAPERS[self.wallpaper];
        if self.background.map(|b| b.0) != Some(self.wallpaper) {
            if let Some((_, id)) = self.background.take() {
                ctx.remove_image(id);
            }
            self.background = Some((self.wallpaper, ctx.add_image(1440, 960, wall.render(1440, 960))));
        }
        let s = ctx.screen;
        let aspect = s.width() / s.height() / 1.5;
        let uv = Rect::from_center_size(vec2(0.5, 0.5), vec2(aspect.min(1.0), aspect.recip().min(1.0)));
        ctx.background().image(s, 0.0, self.background.unwrap().1, uv, Color::WHITE);
        ctx.theme.dark = wall.dark;
    }

    fn sidebar(&mut self, ctx: &mut Context) {
        let side = rect(16.0, 16.0, 222.0, ctx.screen.height() - 32.0);
        Panel::new("gallery", side).padding(15.0).corner(30.0).show(ctx, |ui| {
            ui.padded(vec2(10.0, 6.0), |ui| {
                ui.heading("rust-glass");
                ui.secondary("Beispielseiten");
            });
            if nav_list(ui, &mut self.page, &NAV) && self.page >= 3 {
                self.studio.page = self.page - 3;
            }
            let bottom = rect(ui.max_rect.min.x, ui.max_rect.max.y - 150.0, ui.available_width(), 150.0);
            ui.in_rect("settings", bottom, |ui| {
                ui.spacing = 6.0;
                ui.separator();
                ui.caption("Glas-Tönung");
                let mut tint = ui.ctx.theme.glass_tint;
                if ui.slider(&mut tint, 0.0..=1.0).changed() {
                    ui.ctx.theme.glass_tint = tint;
                }
                ui.caption("Hintergrund");
                let names: Vec<_> = art::WALLPAPERS.iter().map(|w| w.name).collect();
                ComboBox::new(&mut self.wallpaper, &names).width(ui.available_width()).show(ui);
            });
        });
    }

    fn lab(&mut self, ctx: &mut Context, area: Rect) {
        let controls = Rect::from_center_size(
            vec2(area.center().x, area.max.y - 100.0),
            vec2(area.width().min(650.0), 200.0),
        );
        let stage = Rect { min: area.min, max: vec2(area.max.x, controls.min.y - 20.0) };
        let c = stage.center();
        if self.grid {
            let ink = if ctx.theme.dark { Color::white(0.48) } else { Color::black(0.45) };
            let mut p = ctx.background();
            p.clip = stage;
            for i in -((stage.width() / 80.0).ceil() as i32)..=(stage.width() / 80.0).ceil() as i32 {
                let x = c.x + i as f32 * 40.0;
                p.line(vec2(x, stage.min.y), vec2(x, stage.max.y), 1.25, ink);
            }
            for i in -((stage.height() / 80.0).ceil() as i32)..=(stage.height() / 80.0).ceil() as i32 {
                let y = c.y + i as f32 * 40.0;
                p.line(vec2(stage.min.x, y), vec2(stage.max.x, y), 1.25, ink);
            }
            for (i, color) in [0xf48576, 0xffcf6b, 0x55e6bd].into_iter().enumerate() {
                let v = c + vec2(0.0, (i as f32 - 1.0) * 18.0);
                let d = vec2(stage.width() * 0.5, -stage.height() * 0.24);
                p.line(v - d, v + d, 9.0, Color::hex(color));
            }
        }
        let id = Id::new("gallery lens");
        let layer = ctx.layer(id, Order::Content);
        let size = [vec2(318.0, 196.0), vec2(228.0, 228.0), vec2(360.0, 108.0)][self.shape];
        let limit = (stage.size() - size) * 0.5;
        self.lens = self.lens.max(limit * -1.0).min(limit);
        let hit = Rect::from_center_size(c + self.lens, size);
        let response = ctx.interact(id, hit, stage, layer, Sense::Drag);
        if response.held {
            self.lens = (self.lens + response.delta).max(limit * -1.0).min(limit);
        }
        let motion = ctx.animate_vec2(id.with("motion"), self.lens, Tuning::new(0.18, 0.82));
        let velocity = motion.velocity();
        let k = if ctx.theme.reduce_motion {
            1.0
        } else {
            1.0 + 0.14 * ((velocity.x.abs() - velocity.y.abs()) / 850.0).tanh()
        };
        let r = Rect::from_center_size(c + motion.value(), vec2(size.x * k, size.y / k));
        let m = Material {
            refraction: self.bend * 58.0,
            depth: 34.0,
            outer_refraction: self.bend * 15.0,
            outer_depth: 10.0,
            blur: self.blur * 14.0,
            dispersion: 0.065,
            rim: 1.0,
            rim_width: 1.2,
            light_spill: 0.16 * self.bend,
            ..Material::CLEAR
        };
        let mut g = Glass::new(r, if self.shape == 0 { Corner::Radius(56.0) } else { Corner::Capsule }, m);
        g.light_bend = (velocity.x / 1800.0).clamp(-0.5, 0.5);
        ctx.prepare_glass(id, &mut g, false);
        ctx.painter(layer, stage).glass(&g);
        Panel::new("lab controls", controls).padding(20.0).show(ctx, |ui| {
            ui.horizontal(|ui| {
                ui.heading("Glaslabor");
                if ui.add(Button::new("Zentrieren").small()).clicked() {
                    self.lens = Vec2::ZERO;
                }
                ui.add(Toggle::new(&mut self.grid).label("Raster"));
            });
            ui.secondary("Zieh die Linse über den Hintergrund und beobachte den Rand.");
            ui.add(
                Segmented::new(&mut self.shape, &["Kissen", "Kreis", "Kapsel"]).width(ui.available_width()),
            );
            let w = (ui.available_width() - 18.0) * 0.5;
            ui.horizontal(|ui| {
                for (title, v) in [("Brechung", &mut self.bend), ("Unschärfe", &mut self.blur)] {
                    ui.vertical(w, |ui| {
                        ui.spacing = 2.0;
                        ui.strong(title);
                        ui.add(Slider::new(v, 0.0..=1.0).width(w));
                    });
                }
            });
        });
    }

    fn records(&mut self, ctx: &mut Context, area: Rect) {
        if self.covers.is_empty() {
            self.covers = (0..6).map(|i| ctx.add_image(480, 480, art::cover(i, 480))).collect();
        }
        let titles = ["Blue Current", "Solar Echo", "Night Shift", "Glass Garden", "Slow Orbit", "Undertow"];
        let side = (area.height() - 215.0).min(375.0);
        let cover = Rect::from_center_size(area.center() - vec2(0.0, 68.0), Vec2::splat(side));
        let mut p = ctx.background();
        p.shadow(cover, 28.0, 34.0, Color::black(0.5));
        p.image(cover, 28.0, self.covers[self.album], rect(0.0, 0.0, 1.0, 1.0), Color::WHITE);
        let bar = Rect::from_center_size(vec2(cover.center().x, cover.max.y + 3.0), vec2(430.0, 78.0));
        Panel::new("record controls", bar)
            .material(Material { blur: 5.0, ..Material::THICK })
            .padding(20.0)
            .show(ctx, |ui| {
                ui.horizontal(|ui| {
                    if ui.add(Button::icon_only(Icon::Backward)).clicked() {
                        self.album = (self.album + 5) % 6;
                    }
                    ui.vertical(215.0, |ui| {
                        ui.subheading(titles[self.album]);
                    });
                    if ui.add(Button::icon_only(Icon::Heart).selected(self.liked[self.album])).clicked() {
                        self.liked[self.album] = !self.liked[self.album];
                    }
                    if ui.add(Button::icon_only(Icon::Forward)).clicked() {
                        self.album = (self.album + 1) % 6;
                    }
                });
            });
        let shelf = Rect::from_center_size(vec2(bar.center().x, bar.max.y + 68.0), vec2(480.0, 98.0));
        Panel::new("shelf", shelf).padding(16.0).show(ctx, |ui| {
            ui.horizontal(|ui| {
                for (i, image) in self.covers.iter().enumerate() {
                    let r = ui.allocate_response(Vec2::splat(66.0), Sense::Click);
                    if r.clicked() {
                        self.album = i;
                    }
                    let on = ui.ctx.animate_bool(r.id.with("active"), self.album == i, Tuning::SMOOTH);
                    let highlight = ui.ctx.theme.accent.lerp(ui.surface.text_color(), 0.32);
                    let mut p = ui.painter();
                    let rect = r.rect.translate(vec2(0.0, -5.0 * on));
                    p.fill(rect.expand(2.5), 13.0, highlight.alpha(0.75 * on));
                    p.image(rect, 11.0, *image, rust_glass::rect(0.0, 0.0, 1.0, 1.0), Color::WHITE);
                }
            });
        });
    }

    fn controls(&mut self, ctx: &mut Context, area: Rect) {
        let c = area.center();
        let card = Rect::from_center_size(c - vec2(0.0, 47.0), vec2(452.0, 360.0));
        Panel::new("console", card).padding(26.0).show(ctx, |ui| {
            ui.heading(["Licht", "Farben", "Bewegung"][self.tab]);
            ui.space(6.0);
            match self.tab {
                0 => {
                    ui.add(Toggle::new(&mut self.glow).label("Lichtreflexe"));
                    ui.separator();
                    ui.strong("Helligkeit des Glases");
                    let mut tint = ui.ctx.theme.glass_tint;
                    if ui.slider(&mut tint, 0.0..=1.0).changed() {
                        ui.ctx.theme.glass_tint = tint;
                    }
                    let mut opaque = ui.ctx.theme.reduce_transparency;
                    ui.add(Toggle::new(&mut opaque).label("Transparenz reduzieren"));
                    ui.ctx.theme.reduce_transparency = opaque;
                }
                1 => {
                    ui.strong("Akzentfarbe");
                    ui.add(
                        Segmented::new(&mut self.accent, &["Blau", "Pink", "Türkis"])
                            .width(ui.available_width()),
                    );
                    ui.space(12.0);
                    if ui.add(Button::new("Testmeldung").icon(Icon::Bell).prominent()).clicked() {
                        ui.ctx.toast(Some(Icon::Check), "Farbe übernommen");
                    }
                }
                _ => {
                    let mut reduced = ui.ctx.theme.reduce_motion;
                    ui.add(Toggle::new(&mut reduced).label("Bewegung reduzieren"));
                    ui.ctx.theme.reduce_motion = reduced;
                    ui.strong("Elastizität");
                    let mut flex = ui.ctx.theme.lens.liquidity;
                    ui.slider(&mut flex, 0.0..=1.0);
                    ui.ctx.theme.lens.liquidity = flex;
                    ui.ctx.theme.blob.liquidity = flex;
                }
            }
            ui.space(12.0);
            ui.secondary("Zieh die Auswahl unten von Seite zu Seite.");
        });
        TabBar::new(
            &mut self.tab,
            &[(Icon::Sun, "Licht"), (Icon::Palette, "Farben"), (Icon::Drop, "Bewegung")],
        )
        .show_at(ctx, Id::new("console tabs"), c + vec2(0.0, 200.0));
    }
}

impl App for Gallery {
    fn update(&mut self, ctx: &mut Context, _: &FrameInfo) {
        self.studio.timer.tick(ctx.time);
        ctx.theme.accent = [Color::hex(0x3775de), Color::PINK, Color::TEAL][self.accent];
        ctx.theme.thick.rim = if self.glow { Material::THICK.rim } else { 0.0 };
        ctx.theme.thick.refraction = 42.0;
        ctx.theme.thick.outer_depth = 8.0;
        ctx.theme.thick.outer_refraction = 11.0;
        ctx.theme.thick.blur = 7.0;
        self.backdrop(ctx);
        let area = Rect { min: vec2(254.0, 16.0), max: ctx.screen.max - vec2(16.0, 16.0) };
        match self.page {
            0 => self.lab(ctx, area),
            1 => self.records(ctx, area),
            2 => self.controls(ctx, area),
            _ => {
                self.studio.page = self.page - 3;
                self.studio.card(ctx, area.center());
                self.page = self.studio.page + 3;
            }
        }
        self.sidebar(ctx);
    }
}

#[cfg(not(target_arch = "wasm32"))]
#[test]
#[ignore = "requires a graphics adapter"]
fn clock_contrasts_with_light_and_dark_glass() {
    let mut host = super::Headless::new(1100, 720, 1.0).unwrap();
    let mut app = Gallery { page: 3, ..Default::default() };
    for (name, light) in [("Grid", true), ("Aurora", false)] {
        app.wallpaper = art::WALLPAPERS.iter().position(|w| w.name == name).unwrap();
        host.settle(&mut app, 1.0);
        let pixels = host.pixels();
        // Only count neutral glyph pixels inside the dial.
        let mut ink = 0;
        for y in 330..378 {
            for x in 610..728 {
                let i = (y * 1100 + x) * 4;
                if pixels[i..i + 3].iter().all(|&v| if light { v < 60 } else { v > 230 }) {
                    ink += 1;
                }
            }
        }
        assert!(ink > 300, "{name}: only {ink} contrasting pixels");
    }
}
