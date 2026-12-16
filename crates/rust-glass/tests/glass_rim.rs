//! A bright reflection should leave the color of a dark tinted lens visible.
#![cfg(not(target_arch = "wasm32"))]

use rust_glass::headless::Headless;
use rust_glass::prelude::*;

struct Rim {
    strength: f32,
}

impl App for Rim {
    fn update(&mut self, ctx: &mut Context, _: &FrameInfo) {
        let material = Material {
            rim: self.strength,
            rim_width: 2.0,
            rim_base: 1.0,
            inner_glow: 0.0,
            inner_shadow: 0.0,
            dark_edge: 0.0,
            shadow: 0.0,
            tint: Some(Color::hex(0x144878)),
            tint_follow: 0.0,
            ..Material::CLEAR
        };
        let screen = ctx.screen;
        let mut p = ctx.background();
        p.fill(screen, 0.0, Color::BLACK);
        p.glass(&Glass::new(screen.shrink(16.0), 12.0, material));
    }
}

#[test]
#[ignore = "requires a graphics adapter"]
fn bright_rim_keeps_tint_and_respects_material_strength() {
    let mut host = Headless::new(128, 96, 1.0).unwrap();
    let mut render = |strength| {
        host.step(&mut Rim { strength }, 1.0 / 60.0, &[]);
        let pixels = host.pixels();
        let sample = |y| {
            let at = (128 * y + 64) * 4;
            [pixels[at], pixels[at + 1], pixels[at + 2]]
        };
        (sample(17usize), sample(48usize))
    };
    let (off, center) = render(0.0);
    let (on, same_center) = render(1.0);
    assert!(on[0] > off[0] + 20, "rim must remain visible: {off:?} -> {on:?}");
    assert!(on[2] > on[0].saturating_add(45), "washed out rim: {on:?}");
    assert!(center.into_iter().zip(same_center).all(|(a, b)| a.abs_diff(b) <= 2));
}
