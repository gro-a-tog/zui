//! The pictures scene of `bench/scenes.md`: a window of animated pictures,
//! each a picture of its own, where every frame shows each picture's next
//! frame, as zui's side does from its window's clock.
//!
//! gpui's `img` moves an animated image on only in an active window, and
//! the window of the headless platform is never active, so `img` would
//! hold every picture on its first frame here. The view therefore keeps
//! each frame of a picture as an image of its own and the frame's number,
//! and each frame of the window sets the next number and notifies the
//! view, which renders the pictures again with the image of that frame.
//! That is the work `img` does when it moves on: it asks for an animation
//! frame, which notifies the view, and the view renders, lays out and
//! paints every picture again, each with the sprite of its frame.
//!
//! After `f` frames a picture shows its frame `f mod frames`, as on zui's
//! side.

use std::cell::Cell;
use std::rc::Rc;
use std::sync::Arc;

use gpui::{
    Context, IntoElement, ParentElement, Render, RenderImage, Styled, Window, div, img, px,
};
use image::{Frame, Rgba, RgbaImage};

/// What the window shows: how many pictures, the width and height of each
/// in texels, and how many frames each holds.
#[derive(Clone, Copy)]
pub struct Shape {
    pub pictures: usize,
    pub side: u32,
    pub frames: usize,
}

impl Default for Shape {
    fn default() -> Self {
        Self {
            pictures: 24,
            side: 64,
            frames: 8,
        }
    }
}

/// The byte that fills frame `frame` of picture `picture`, so that no two
/// frames of a picture hold the same texels.
fn fill_of(picture: usize, frame: usize) -> u8 {
    (picture * 16 + frame + 1) as u8
}

pub struct PicturesView {
    shape: Shape,
    /// The frames of each picture, each an image of its own.
    pictures: Vec<Vec<Arc<RenderImage>>>,
    frame: usize,
    renders: Rc<Cell<usize>>,
}

impl PicturesView {
    pub fn new(shape: Shape, renders: Rc<Cell<usize>>) -> Self {
        let pictures = (0..shape.pictures)
            .map(|picture| {
                (0..shape.frames)
                    .map(|frame| {
                        let fill = fill_of(picture, frame);
                        let texels = RgbaImage::from_pixel(shape.side, shape.side, Rgba([fill; 4]));
                        Arc::new(RenderImage::new(vec![Frame::new(texels)]))
                    })
                    .collect()
            })
            .collect();
        Self {
            shape,
            pictures,
            frame: 0,
            renders,
        }
    }

    /// Sets the frame that every picture shows after `frame` frames of the
    /// window, and notifies the view so that it renders again.
    pub fn advance(&mut self, frame: usize, cx: &mut Context<Self>) {
        self.frame = frame % self.shape.frames;
        cx.notify();
    }

    pub fn frame(&self) -> usize {
        self.frame
    }
}

impl Render for PicturesView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        let side = px(self.shape.side as f32);
        let frame = self.frame;
        div()
            .size_full()
            .flex()
            .flex_row()
            .flex_wrap()
            .p(px(8.))
            .gap(px(8.))
            .children(
                self.pictures
                    .iter()
                    .map(move |frames| img(frames[frame].clone()).w(side).h(side)),
            )
    }
}
