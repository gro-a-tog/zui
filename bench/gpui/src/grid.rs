use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    App, Context, Div, Entity, SharedString, StyleRefinement, Window, div, prelude::*, px, rgb,
    white,
};

pub const FONT_FAMILY: &str = "Liberation Sans";
pub const FONT_SIZE: f32 = 10.;
pub const LINE_HEIGHT: f32 = 12.;
pub const ROW_BACKGROUND: u32 = 0x202020;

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
        }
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
            Rows::Inline { versions, .. } => versions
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
