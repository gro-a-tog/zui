//! The table scene of `bench/scenes.md`, written the way an app uses gpui: a
//! `uniform_list` of 100,000 rows of five cells that a wheel scrolls between
//! frames. gpui builds the rows that reach into the list's bounds, and none
//! past them, so every frame builds and lays out the rows that show.

use std::cell::Cell;
use std::ops::Range;
use std::rc::Rc;

use gpui::{
    Context, Div, Pixels, Point, UniformListScrollHandle, Window, div, point, prelude::*, px, rgb,
    uniform_list,
};

pub const ROWS: usize = 100_000;
pub const CELLS: usize = 5;
pub const ROW_HEIGHT: f32 = 24.;
const ROW_PAD: f32 = 2.;
const GAP: f32 = 2.;
const CELL_HEIGHT: f32 = 20.;
const EVEN_ROW: u32 = 0x202020;
const ODD_ROW: u32 = 0x262626;
pub const WINDOW_HEIGHT: f32 = 1080.;

/// How far the wheel scrolls the table between two frames.
pub const SCROLL_STEP: f32 = 40.;
/// Where the wheel turns: the middle of the window, inside the list.
pub const SCROLL_POINT: Point<Pixels> = point(px(960.), px(540.));

fn row_color(row: usize) -> u32 {
    if row % 2 == 0 { EVEN_ROW } else { ODD_ROW }
}

fn cell_color(row: usize, index: usize) -> u32 {
    ((row * 31 + index * 17) % (1 << 24)) as u32
}

/// The rows that reach into the window when the table is scrolled down by
/// `offset`. A finished scene holds these rows and their cells, and no more.
pub fn rows_that_show(offset: f32) -> Range<usize> {
    let first = (offset / ROW_HEIGHT).floor() as usize;
    let end = ((offset + WINDOW_HEIGHT) / ROW_HEIGHT).ceil() as usize;
    first..end.min(ROWS)
}

/// The colors of every rectangle a finished scene holds at `offset`, each
/// row's background and then its cells, one entry per rectangle.
pub fn painted_colors(offset: f32) -> Vec<u32> {
    rows_that_show(offset)
        .flat_map(|row| {
            std::iter::once(row_color(row)).chain((0..CELLS).map(move |c| cell_color(row, c)))
        })
        .collect()
}

/// How far the table has scrolled, and the next turn of the wheel.
pub struct Scroller {
    offset: f32,
}

impl Scroller {
    /// How far the table scrolls at most: every row less the window.
    pub const LIMIT: f32 = ROWS as f32 * ROW_HEIGHT - WINDOW_HEIGHT;

    pub fn new() -> Self {
        Self { offset: 0. }
    }

    /// How far down the table is scrolled.
    pub fn offset(&self) -> f32 {
        self.offset
    }

    /// The downward scroll that moves the table on by `SCROLL_STEP`, or back
    /// to the top when that would pass the end.
    pub fn next(&mut self) -> f32 {
        let to = if self.offset + SCROLL_STEP > Self::LIMIT {
            0.
        } else {
            self.offset + SCROLL_STEP
        };
        let delta = to - self.offset;
        self.offset = to;
        delta
    }
}

/// How many rows the list built since the last `take`, counted as the list's
/// callback asks for them.
#[derive(Default)]
pub struct RowsBuilt(Cell<usize>);

impl RowsBuilt {
    pub fn take(&self) -> usize {
        self.0.take()
    }
}

pub struct TableView {
    handle: UniformListScrollHandle,
    rows_built: Rc<RowsBuilt>,
}

impl TableView {
    pub fn new(rows_built: Rc<RowsBuilt>) -> Self {
        Self {
            handle: UniformListScrollHandle::new(),
            rows_built,
        }
    }

    /// How far down gpui has scrolled the list, as a positive distance.
    pub fn offset(&self) -> Pixels {
        -self.handle.0.borrow().base_handle.offset().y
    }
}

fn row(row: usize) -> Div {
    div()
        .flex()
        .w_full()
        .h(px(ROW_HEIGHT))
        .p(px(ROW_PAD))
        .gap(px(GAP))
        .bg(rgb(row_color(row)))
        .children((0..CELLS).map(|index| {
            div()
                .flex_1()
                .h(px(CELL_HEIGHT))
                .bg(rgb(cell_color(row, index)))
        }))
}

impl Render for TableView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        let rows_built = self.rows_built.clone();
        div().size_full().flex().flex_col().child(
            uniform_list("table", ROWS, move |range, _, _| {
                rows_built.0.set(rows_built.0.get() + range.len());
                range.map(row).collect::<Vec<_>>()
            })
            .size_full()
            .track_scroll(&self.handle),
        )
    }
}
