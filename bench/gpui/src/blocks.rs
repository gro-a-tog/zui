//! The blocks scene of `bench/scenes.md`: a thousand blocks in block flow,
//! in a container whose width changes at each frame, as zui's side lays
//! them out in a window whose width changes.
//!
//! gpui lays out block flow through Taffy, which `Styled::block` asks for,
//! as `.audit/probes/layout-block/taffy/` drives Taffy alone. The container
//! is a block 800 wide in an even frame and 801 in an odd one, and holds
//! blocks 20 high with a top margin of 10 and a bottom margin of 6, which
//! collapse between siblings, every third half as wide and centered by
//! `auto` margins. gpui's headless window keeps the size it opened with,
//! so the view keeps the width, and each frame sets the next one and
//! notifies the view, which renders the blocks again, as gpui renders a
//! window's views again when it resizes.

use std::cell::{Cell, RefCell};
use std::rc::Rc;

use gpui::{
    Bounds, Context, Div, IntoElement, ParentElement, Pixels, Render, Styled, Window, div, px,
    relative,
};

pub const COUNT: usize = 1000;
/// The height of a block, and its top and bottom margins.
pub const BLOCK_HEIGHT: f32 = 20.;
pub const MARGIN_TOP: f32 = 10.;
pub const MARGIN_BOTTOM: f32 = 6.;

/// The width of the container in frame `frame`.
pub fn width_at(frame: usize) -> f32 {
    if frame % 2 == 0 { 800. } else { 801. }
}

/// Whether block `index` is half as wide as the container and centered.
fn is_half(index: usize) -> bool {
    index % 3 == 2
}

/// Block `index` of the page.
fn block(index: usize) -> Div {
    let block = div()
        .block()
        .h(px(BLOCK_HEIGHT))
        .mt(px(MARGIN_TOP))
        .mb(px(MARGIN_BOTTOM));
    if is_half(index) {
        block.w(relative(0.5)).mx_auto()
    } else {
        block
    }
}

/// Where block `index` stands in a container `width` wide, as zui's side
/// places it: its left edge and width on whole pixels, and its top from
/// the first block's, 30 down for each block, since the margins between
/// two blocks collapse into the larger.
pub fn place_of(index: usize, width: f32) -> (f32, f32, f32) {
    let top = (BLOCK_HEIGHT + MARGIN_TOP) * index as f32;
    if !is_half(index) {
        return (0., top, width);
    }
    let left = (width / 4. + 0.5).floor();
    let right = (width * 3. / 4. + 0.5).floor();
    (left, top, right - left)
}

/// Whether `bounds`, the blocks of a frame of a container `width` wide,
/// stand where `place_of` says.
pub fn places_match(bounds: &[Bounds<Pixels>], width: f32) -> bool {
    let Some(first) = bounds.first() else {
        return false;
    };
    bounds.len() == COUNT
        && bounds.iter().enumerate().all(|(index, bounds)| {
            let (x, y, w) = place_of(index, width);
            f32::from(bounds.origin.x) == x
                && f32::from(bounds.origin.y - first.origin.y) == y
                && f32::from(bounds.size.width) == w
                && f32::from(bounds.size.height) == BLOCK_HEIGHT
        })
}

pub struct BlocksView {
    width: f32,
    renders: Rc<Cell<usize>>,
    /// Where the next render's blocks go once their container is
    /// prepainted, when `watch` asked for it.
    placed: Option<Rc<RefCell<Vec<Bounds<Pixels>>>>>,
}

impl BlocksView {
    pub fn new(renders: Rc<Cell<usize>>) -> Self {
        Self {
            width: width_at(0),
            renders,
            placed: None,
        }
    }

    /// Sets the width of frame `frame`, and notifies the view so that it
    /// renders again.
    pub fn advance(&mut self, frame: usize, cx: &mut Context<Self>) {
        self.width = width_at(frame);
        cx.notify();
    }

    /// Asks the next render to keep where its blocks go, which the
    /// measured frames do not, and notifies the view.
    pub fn watch(&mut self, cx: &mut Context<Self>) -> Rc<RefCell<Vec<Bounds<Pixels>>>> {
        let placed = self.placed.get_or_insert_default().clone();
        cx.notify();
        placed
    }

    pub fn width(&self) -> f32 {
        self.width
    }
}

impl Render for BlocksView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        let container = div()
            .block()
            .w(px(self.width))
            .children((0..COUNT).map(block));
        match self.placed.clone() {
            Some(placed) => container.on_children_prepainted(move |bounds, _, _| *placed.borrow_mut() = bounds),
            None => container,
        }
    }
}
