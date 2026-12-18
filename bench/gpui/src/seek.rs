//! The seek scene of `bench/scenes.md`: a path of views, the innermost of
//! which holds a video player's controls, whose seek bar code moves at each
//! frame, as zui's side moves it with the slider's animation of the fill's
//! width.
//!
//! gpui plays no video in a headless window and has no controls of its
//! own, so the innermost view builds the elements of zui's controls under
//! the sheet of `bench/zui/seek.zig`: the picture, a row with a play
//! button, the seek bar's track, fill and thumb, the time, a mute button,
//! the volume's track, fill and thumb, and the speed. A square stands for
//! each button's glyph. The view keeps the place, and each frame sets the
//! place of the frame and notifies the view, as an app moves a value from
//! code with gpui. Every view on the path renders in each frame, since a
//! notify marks the views around the one it names, and none is cached.
//!
//! The place of frame `f` is `f / RATE` seconds, as on zui's side, whose
//! clock each frame moves by a sixtieth of a second.

use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    AnyView, App, AppContext, Context, Div, Hsla, IntoElement, ParentElement, Render, Styled,
    Window, div, px, relative, rgb,
};

use crate::grid::FONT_FAMILY;

/// The length of the video in seconds.
pub const SECONDS: f32 = 20.;
/// The frames of the screen in a second.
pub const RATE: usize = 60;
pub const PLAYER_WIDTH: f32 = 640.;
pub const PLAYER_HEIGHT: f32 = 400.;
/// The colors of the seek bar's fill and track, which the check finds the
/// bar by, as zui's side gives them.
pub const BAR: u32 = 0xe0483c;
pub const TRACK: u32 = 0x3a4151;

/// The elements of one view of the path: its column and its header.
pub const LAYER_ELEMENTS: usize = 2;
/// The elements and texts of the player: the player, the picture, the row,
/// the play button and its glyph, the seek bar's four, the time, its place
/// and its length with a text each and the stroke between, the mute button
/// and its glyph, the volume's four, and the speed button and its text.
pub const PLAYER_ELEMENTS: usize = 23;

/// The place of frame `frame`, in seconds.
pub fn place_at(frame: usize) -> f32 {
    frame as f32 / RATE as f32
}

/// The place as the controls write it, as minutes and seconds.
fn clock(seconds: f32) -> String {
    let whole = seconds.max(0.) as u32;
    format!("{}:{:02}", whole / 60, whole % 60)
}

/// One view of the path: a column with a header row, and in the rest of
/// it the next view.
pub struct Layer {
    next: AnyView,
    is_root: bool,
    renders: Rc<Cell<usize>>,
}

impl Render for Layer {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        let column = div().flex().flex_col().p(px(8.)).gap(px(8.)).bg(rgb(0x111318));
        let column = if self.is_root {
            column.size_full()
        } else {
            column.w_full().flex_1().min_h(px(0.))
        };
        column
            .child(div().w_full().h(px(24.)).flex_none().bg(rgb(0x1c1f26)))
            .child(self.next.clone())
    }
}

/// The player: its picture and the controls under it.
pub struct PlayerView {
    place: f32,
    renders: Rc<Cell<usize>>,
}

impl PlayerView {
    /// Sets the place of frame `frame`, and notifies the view so that it
    /// renders again.
    pub fn advance(&mut self, frame: usize, cx: &mut Context<Self>) {
        self.place = place_at(frame);
        cx.notify();
    }

    pub fn place(&self) -> f32 {
        self.place
    }
}

/// A button of the controls, 34 high, round, as zui's sheet draws one.
fn button() -> Div {
    div()
        .flex()
        .flex_row()
        .flex_none()
        .items_center()
        .justify_center()
        .min_w(px(34.))
        .h(px(34.))
        .px(px(6.))
        .rounded(px(17.))
}

/// What stands for a glyph of `size`, in the text's color.
fn glyph(size: f32, color: Hsla) -> Div {
    div().w(px(size)).h(px(size)).bg(color)
}

/// A slider whose fill covers `share` of its track, as `.slider` and its
/// parts are drawn by zui's sheet.
fn slider(share: f32, fill: u32, track: u32) -> Div {
    div()
        .flex()
        .flex_row()
        .items_center()
        .h(px(24.))
        .px(px(7.))
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .w_full()
                .h(px(4.))
                .rounded(px(2.))
                .bg(rgb(track))
                .child(div().h_full().w(relative(share)).rounded(px(2.)).bg(rgb(fill)))
                .child(
                    div()
                        .flex_none()
                        .w(px(14.))
                        .h(px(14.))
                        .mx(px(-7.))
                        .my(px(-5.))
                        .rounded(px(7.))
                        .bg(rgb(0xffffff)),
                ),
        )
}

impl Render for PlayerView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        let text: Hsla = rgb(0xe6e9ef).into();
        div()
            .flex()
            .flex_col()
            .flex_none()
            .w(px(PLAYER_WIDTH))
            .h(px(PLAYER_HEIGHT))
            .overflow_hidden()
            .rounded(px(10.))
            .bg(rgb(0x000000))
            .child(div().flex_1().w_full().min_h(px(0.)))
            .child(
                div()
                    .flex()
                    .flex_row()
                    .items_center()
                    .gap(px(10.))
                    .w_full()
                    .px(px(14.))
                    .py(px(8.))
                    .bg(rgb(0x1c1f26))
                    .text_color(text)
                    .text_size(px(14.))
                    .font_family(FONT_FAMILY)
                    .child(button().bg(rgb(0xe5484d)).child(glyph(20., rgb(0xffffff).into())))
                    .child(slider(self.place / SECONDS, BAR, TRACK).flex_1().min_w(px(60.)))
                    .child(
                        div()
                            .flex()
                            .flex_row()
                            .flex_none()
                            .gap(px(5.))
                            .text_color(rgb(0x9aa3b2))
                            .child(div().text_color(text).child(clock(self.place)))
                            .child("/")
                            .child(div().child(clock(SECONDS))),
                    )
                    .child(button().child(glyph(20., text)))
                    .child(slider(1., 0xe5484d, 0x3a4150).flex_none().w(px(90.)))
                    .child(
                        button()
                            .min_w(px(52.))
                            .border_2()
                            .border_color(rgb(0x3a4150))
                            .text_size(px(13.))
                            .child("1×"),
                    ),
            )
    }
}

/// Builds the path of `depth` views with the player in the innermost, and
/// returns the root and the player. `renders` counts the bodies of every
/// view.
pub fn build(depth: usize, renders: Rc<Cell<usize>>, cx: &mut App) -> (gpui::Entity<Layer>, gpui::Entity<PlayerView>) {
    let player = cx.new(|_| PlayerView {
        place: 0.,
        renders: renders.clone(),
    });
    let mut next: AnyView = player.clone().into();
    for _ in 1..depth {
        let layer = cx.new(|_| Layer {
            next: next.clone(),
            is_root: false,
            renders: renders.clone(),
        });
        next = layer.into();
    }
    let root = cx.new(|_| Layer {
        next,
        is_root: true,
        renders,
    });
    (root, player)
}

/// The share of the seek bar's track that its fill covers, from the quads
/// of the finished scene, which gpui splits where a quad is rounded: the
/// width of the fill's quads over the width of the track's. Null when the
/// scene holds no such quads.
pub fn bar_share(quads: &[gpui::Quad]) -> Option<f32> {
    let extent = |color: u32| {
        let wanted: Hsla = rgb(color).into();
        let mut span: Option<(f32, f32)> = None;
        for quad in quads {
            if quad.background.as_solid() != Some(wanted) {
                continue;
            }
            let left = quad.bounds.origin.x.0;
            let right = left + quad.bounds.size.width.0;
            span = Some(span.map_or((left, right), |(low, high)| (low.min(left), high.max(right))));
        }
        span.map(|(low, high)| high - low)
    };
    let track = extent(TRACK)?;
    Some(extent(BAR).unwrap_or(0.) / track)
}
