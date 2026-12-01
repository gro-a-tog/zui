use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    App, Context, Div, Entity, Pixels, Point, ScrollHandle, SharedString, Stateful,
    StyleRefinement, Window, div, point, prelude::*, px, rgb, white,
};

pub const FONT_FAMILY: &str = "Liberation Sans";
pub const FONT_SIZE: f32 = 10.;
pub const LINE_HEIGHT: f32 = 12.;
pub const ROW_BACKGROUND: u32 = 0x202020;

/// The height of the scroll container of `scroll`, half the window.
pub const SCROLL_HEIGHT: f32 = 540.;
/// How far `scroll` scrolls the grid between two frames.
pub const SCROLL_STEP: f32 = 3.;
/// Where the wheel of `scroll` turns, inside the scroll container.
pub const SCROLL_POINT: Point<Pixels> = point(px(960.), px(270.));

#[derive(Clone, Copy, PartialEq)]
pub enum Style {
    Styled,
    Plain,
}

#[derive(Clone, Copy)]
pub struct Grid {
    pub rows: usize,
    pub cells: usize,
    style: Style,
    cell_h: f32,
    row_pad: f32,
    gap: f32,
    fixed_w: f32,
    root_pad: f32,
}

impl Grid {
    pub const SMALL: Grid = Grid {
        rows: 50,
        cells: 20,
        style: Style::Styled,
        cell_h: 12.,
        row_pad: 2.,
        gap: 2.,
        fixed_w: 48.,
        root_pad: 8.,
    };

    pub const LARGE: Grid = Grid {
        rows: 100,
        cells: 100,
        style: Style::Styled,
        cell_h: 6.,
        row_pad: 1.,
        gap: 2.,
        fixed_w: 8.,
        root_pad: 8.,
    };

    pub fn with_style(self, style: Style) -> Self {
        Self { style, ..self }
    }

    pub fn elements(&self) -> usize {
        1 + self.rows + self.rows * self.cells
    }

    pub fn is_plain(&self) -> bool {
        self.style == Style::Plain
    }

    /// The height of the root's content: its padding, the rows and the gaps between them.
    pub fn content_height(&self) -> f32 {
        let rows = self.rows as f32;
        2. * self.root_pad + rows * (self.cell_h + 2. * self.row_pad) + (rows - 1.) * self.gap
    }

    fn color(row: usize, index: usize, version: u32) -> u32 {
        ((row * 31 + index * 17 + version as usize) % (1 << 24)) as u32
    }

    fn root(&self) -> Div {
        div()
            .size_full()
            .flex()
            .flex_col()
            .p(px(self.root_pad))
            .gap(px(self.gap))
    }

    // The rows sit here as they sit in the root of the other variants.
    fn scroll_container(&self, handle: &ScrollHandle) -> Stateful<Div> {
        div()
            .id("grid")
            .w_full()
            .h(px(SCROLL_HEIGHT))
            .flex()
            .flex_col()
            .p(px(self.root_pad))
            .gap(px(self.gap))
            .overflow_y_scroll()
            .track_scroll(handle)
    }

    fn row(&self, row: usize, versions: &[u32], labels: Option<&[SharedString]>) -> Div {
        let styled = self.style == Style::Styled;
        div()
            .flex()
            .p(px(self.row_pad))
            .gap(px(self.gap))
            .bg(rgb(ROW_BACKGROUND))
            .when(styled, |row| row.rounded(px(4.)))
            .children(versions.iter().enumerate().map(|(index, &version)| {
                let cell = div()
                    .h(px(self.cell_h))
                    .bg(rgb(Self::color(row, index, version)))
                    .when(styled, |cell| {
                        cell.border_1().border_color(white()).rounded(px(3.))
                    });
                let cell = if index % 2 == 0 {
                    cell.flex_1()
                } else {
                    cell.w(px(self.fixed_w))
                };
                match labels {
                    Some(labels) => cell.overflow_hidden().child(labels[index].clone()),
                    None => cell,
                }
            }))
    }

    // A cached view is laid out from this style alone and never measured from its cells.
    fn row_style(&self) -> StyleRefinement {
        StyleRefinement::default()
            .w_full()
            .h(px(self.cell_h + 2. * self.row_pad))
    }
}

#[derive(Clone, Copy, PartialEq)]
pub enum Variant {
    Rebuild,
    OneCell,
    Text,
    Scroll,
}

/// How far `scroll` has scrolled the grid, and the next turn of the wheel.
pub struct Scroller {
    offset: f32,
    limit: f32,
}

impl Scroller {
    pub fn new(grid: Grid) -> Self {
        Self {
            offset: 0.,
            limit: grid.content_height() - SCROLL_HEIGHT,
        }
    }

    /// How far the grid scrolls down at most.
    pub fn limit(&self) -> f32 {
        self.limit
    }

    /// How far down the grid is scrolled.
    pub fn offset(&self) -> f32 {
        self.offset
    }

    /// The downward scroll that moves the grid on by `SCROLL_STEP`, or back to
    /// the top when that would pass the end of its content.
    pub fn next(&mut self) -> f32 {
        let to = if self.offset + SCROLL_STEP > self.limit {
            0.
        } else {
            self.offset + SCROLL_STEP
        };
        let delta = to - self.offset;
        self.offset = to;
        delta
    }
}

#[derive(Default)]
pub struct Counters {
    pub root_renders: Cell<usize>,
    pub row_renders: Cell<usize>,
    pub cells_built: Cell<usize>,
}

impl Counters {
    pub fn take(&self) -> [usize; 3] {
        [
            self.root_renders.take(),
            self.row_renders.take(),
            self.cells_built.take(),
        ]
    }
}

fn add(counter: &Cell<usize>, amount: usize) {
    counter.set(counter.get() + amount);
}

pub struct GridView {
    grid: Grid,
    rows: Rows,
    counters: Rc<Counters>,
}

enum Rows {
    Inline {
        versions: Vec<u32>,
        labels: Option<Vec<SharedString>>,
    },
    Cached(Vec<Entity<Row>>),
    Scrolled {
        versions: Vec<u32>,
        handle: ScrollHandle,
    },
}

struct Row {
    grid: Grid,
    row: usize,
    versions: Vec<u32>,
    counters: Rc<Counters>,
}

impl GridView {
    pub fn new(
        grid: Grid,
        variant: Variant,
        counters: Rc<Counters>,
        cx: &mut Context<Self>,
    ) -> Self {
        let rows = match variant {
            Variant::Rebuild | Variant::Text => Rows::Inline {
                versions: vec![0; grid.rows * grid.cells],
                labels: (variant == Variant::Text).then(|| {
                    (0..grid.rows * grid.cells)
                        .map(|cell| format!("r{}c{}", cell / grid.cells, cell % grid.cells).into())
                        .collect()
                }),
            },
            Variant::Scroll => Rows::Scrolled {
                versions: vec![0; grid.rows * grid.cells],
                handle: ScrollHandle::new(),
            },
            Variant::OneCell => Rows::Cached(
                (0..grid.rows)
                    .map(|row| {
                        cx.new(|_| Row {
                            grid,
                            row,
                            versions: vec![0; grid.cells],
                            counters: counters.clone(),
                        })
                    })
                    .collect(),
            ),
        };
        Self {
            grid,
            rows,
            counters,
        }
    }

    pub fn advance(&mut self, frame: usize, cx: &mut Context<Self>) {
        match &mut self.rows {
            Rows::Inline { versions, .. } => {
                versions.fill(frame as u32);
                cx.notify();
            }
            Rows::Cached(rows) => {
                let cell = frame % (self.grid.rows * self.grid.cells);
                rows[cell / self.grid.cells].update(cx, |row, cx| {
                    row.versions[cell % self.grid.cells] += 1;
                    cx.notify();
                });
            }
            // The wheel is the change, and gpui keeps the offset it moves.
            Rows::Scrolled { .. } => {}
        }
    }

    pub fn scroll_handle(&self) -> Option<&ScrollHandle> {
        match &self.rows {
            Rows::Scrolled { handle, .. } => Some(handle),
            _ => None,
        }
    }

    /// How many rows a finished scene paints and the colors of the cells it
    /// paints. gpui leaves a primitive out of its scene when the clip hides
    /// all of it, so `scroll` holds only what its container shows.
    pub fn painted(&self, cx: &App) -> (usize, Vec<u32>) {
        let Rows::Scrolled { versions, handle } = &self.rows else {
            return (self.grid.rows, self.cell_colors(cx));
        };
        let view = handle.bounds();
        let shift = handle.offset().y;
        let shows = |top: Pixels, height: f32| {
            top + shift < view.bottom() && top + shift + px(height) > view.top()
        };
        let mut rows = 0;
        let mut colors = Vec::new();
        for (row, versions) in versions.chunks(self.grid.cells).enumerate() {
            let bounds = handle.bounds_for_item(row).expect("every row is laid out");
            rows += usize::from(shows(bounds.top(), f32::from(bounds.size.height)));
            if shows(bounds.top() + px(self.grid.row_pad), self.grid.cell_h) {
                colors.extend(
                    versions
                        .iter()
                        .enumerate()
                        .map(|(index, &version)| Grid::color(row, index, version)),
                );
            }
        }
        (rows, colors)
    }

    pub fn cell_colors(&self, cx: &App) -> Vec<u32> {
        let colors = |row: usize, versions: &[u32]| {
            versions
                .iter()
                .enumerate()
                .map(|(index, &version)| Grid::color(row, index, version))
                .collect::<Vec<_>>()
        };
        match &self.rows {
            Rows::Inline { versions, .. } | Rows::Scrolled { versions, .. } => versions
                .chunks(self.grid.cells)
                .enumerate()
                .flat_map(|(row, versions)| colors(row, versions))
                .collect(),
            Rows::Cached(rows) => rows
                .iter()
                .enumerate()
                .flat_map(|(row, entity)| colors(row, &entity.read(cx).versions))
                .collect(),
        }
    }
}

impl Render for GridView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        add(&self.counters.root_renders, 1);
        let grid = self.grid;
        match &self.rows {
            Rows::Inline { versions, labels } => {
                add(&self.counters.cells_built, versions.len());
                let root = match labels {
                    Some(_) => grid
                        .root()
                        .font_family(FONT_FAMILY)
                        .text_size(px(FONT_SIZE))
                        .line_height(px(LINE_HEIGHT))
                        .whitespace_nowrap(),
                    None => grid.root(),
                };
                root.children(
                    versions
                        .chunks(grid.cells)
                        .enumerate()
                        .map(|(row, versions)| {
                            let labels = labels
                                .as_ref()
                                .map(|labels| &labels[row * grid.cells..][..grid.cells]);
                            grid.row(row, versions, labels)
                        }),
                )
            }
            Rows::Cached(rows) => {
                let style = grid.row_style();
                grid.root()
                    .children(rows.iter().map(|row| row.clone().cached(style.clone())))
            }
            Rows::Scrolled { versions, handle } => {
                add(&self.counters.cells_built, versions.len());
                div().size_full().flex().flex_col().child(
                    grid.scroll_container(handle).children(
                        versions
                            .chunks(grid.cells)
                            .enumerate()
                            .map(|(row, versions)| grid.row(row, versions, None)),
                    ),
                )
            }
        }
    }
}

impl Render for Row {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        add(&self.counters.row_renders, 1);
        add(&self.counters.cells_built, self.versions.len());
        self.grid.row(self.row, &self.versions, None).size_full()
    }
}
