//! The light scene of `bench/scenes.md`: a card under a light that follows
//! the pointer. The view hears each move of the mouse, keeps the place, and
//! renders the card again, as an app does it with gpui.
//!
//! gpui draws no radial gradient and turns no element in space, so a linear
//! gradient lights the card from its left edge to where the pointer is, and
//! the card does not lean. Its frame does less than zui's.

use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    Background, Context, InteractiveElement, IntoElement, MouseMoveEvent, ParentElement, Pixels,
    Point, Render, Styled, Window, div, linear_color_stop, linear_gradient, point, px, rgb,
};

/// The card's place in the window, in whole pixels, as on zui's side.
pub const LEFT: usize = 40;
pub const TOP: usize = 40;
pub const WIDTH: usize = 480;
pub const HEIGHT: usize = 320;
/// The bars the card holds.
pub const BARS: usize = 8;

/// Where the pointer is at frame `frame`.
pub fn pointer_at(frame: usize) -> Point<Pixels> {
    point(
        px((LEFT + frame * 7 % WIDTH) as f32),
        px((TOP + frame * 3 % HEIGHT) as f32),
    )
}

/// The background of the card with the pointer at `pointer`.
pub fn background(pointer: Point<Pixels>) -> Background {
    linear_gradient(
        90.,
        linear_color_stop(rgb(0x3b82f6), 0.),
        linear_color_stop(
            rgb(0x1c1f26),
            (f32::from(pointer.x) - LEFT as f32) / WIDTH as f32,
        ),
    )
}

pub struct LightView {
    pointer: Point<Pixels>,
    renders: Rc<Cell<usize>>,
}

impl LightView {
    pub fn new(renders: Rc<Cell<usize>>) -> Self {
        Self {
            pointer: pointer_at(0),
            renders,
        }
    }
}

impl Render for LightView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        div().size_full().p(px(LEFT as f32)).child(
            div()
                .id("card")
                .on_mouse_move(cx.listener(|view, event: &MouseMoveEvent, _, cx| {
                    view.pointer = event.position;
                    cx.notify();
                }))
                .flex()
                .flex_col()
                .gap(px(8.))
                .w(px(WIDTH as f32))
                .h(px(HEIGHT as f32))
                .p(px(24.))
                .rounded(px(16.))
                .bg(background(self.pointer))
                .children(
                    (0..BARS).map(|_| div().w_full().h(px(16.)).rounded(px(4.)).bg(rgb(0x3a4151))),
                ),
        )
    }
}
