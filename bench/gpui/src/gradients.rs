//! The gradients scene of `bench/scenes.md`: a hundred dots whose
//! backgrounds are gradients sized by a radius that code moves at each
//! frame, as zui's side moves `--r` with a transition of its sheet.
//!
//! gpui draws no radial gradient, so each dot is a linear gradient from its
//! color to transparent whose second stop sits at the radius over the dot's
//! width: a hundred quads with a gradient each, whose stop moves with the
//! radius. The view keeps the radius, and each frame sets the next one and
//! notifies the view, which renders the dots again, as an app moves a value
//! from code with gpui.
//!
//! The radius of frame `f` is `FROM + (TO - FROM) * f / SECONDS`, as on
//! zui's side, whose transition runs for `SECONDS` of a clock that each
//! frame moves by one.

use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    Background, Context, IntoElement, ParentElement, Render, Styled, Window, div,
    linear_color_stop, linear_gradient, px, rgb, transparent_black,
};

pub const DOTS: usize = 100;
/// The width and height of a dot.
pub const SIZE: f32 = 96.;
/// The radius in pixels before the change and after it.
pub const FROM: f32 = 8.;
pub const TO: f32 = 48.;
pub const SECONDS: f32 = 1000.;
/// The colors the dots take in turn.
pub const TINTS: [u32; 5] = [0x3b82f6, 0x10b981, 0xf59e0b, 0xb91c1c, 0x8b5cf6];

/// The radius that frame `frame` shows.
pub fn radius_at(frame: usize) -> f32 {
    FROM + (TO - FROM) * (frame as f32 / SECONDS)
}

/// The background of a dot of color `tint` at radius `radius`.
pub fn background(tint: u32, radius: f32) -> Background {
    linear_gradient(
        90.,
        linear_color_stop(rgb(tint), 0.),
        linear_color_stop(transparent_black(), radius / SIZE),
    )
}

pub struct GradientsView {
    radius: f32,
    renders: Rc<Cell<usize>>,
}

impl GradientsView {
    pub fn new(renders: Rc<Cell<usize>>) -> Self {
        Self {
            radius: FROM,
            renders,
        }
    }

    /// Sets the radius of frame `frame`, and notifies the view so that it
    /// renders again.
    pub fn advance(&mut self, frame: usize, cx: &mut Context<Self>) {
        self.radius = radius_at(frame);
        cx.notify();
    }

    pub fn radius(&self) -> f32 {
        self.radius
    }
}

impl Render for GradientsView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        let radius = self.radius;
        div()
            .size_full()
            .flex()
            .flex_row()
            .flex_wrap()
            .p(px(8.))
            .gap(px(8.))
            .children((0..DOTS).map(move |dot| {
                div()
                    .w(px(SIZE))
                    .h(px(SIZE))
                    .bg(background(TINTS[dot % TINTS.len()], radius))
            }))
    }
}
