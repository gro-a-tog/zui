//! The paragraph scene of `bench/scenes.md`: one view whose `render` lays
//! out a `StyledText` of 1,000 words in 50 runs, in a column of a width the
//! view keeps.
//!
//! Run r is regular, bold, red, italic, or bold and blue, by r % 5, at 14
//! pixels, in the family the grid's `text` variant uses. Each word is two to
//! nine letters that a generator seeded with the frame's number picks, as
//! zui's side and `.audit/probes/layout-inline` pick them.
//!
//! - cold: new words in every frame, which no cache holds.
//! - warm: the same words, and a width that goes from one of two to the
//!   other, which moves every line.
//! - unchanged: the same words at the same width, with the view notified,
//!   so that it renders again and gpui's line layout cache answers.

use std::cell::Cell;
use std::rc::Rc;

use gpui::{
    Context, Font, FontStyle, FontWeight, Hsla, IntoElement, ParentElement, Render, SharedString,
    Styled, StyledText, TextRun, Window, div, font, px, rgb,
};

use crate::grid::FONT_FAMILY;

pub const RUNS: usize = 50;
pub const PER_RUN: usize = 20;
pub const FONT_SIZE: f32 = 14.;
/// The two widths of the column: warm goes from one to the other.
pub const WIDTH: f32 = 600.;
pub const OTHER_WIDTH: f32 = 640.;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Variant {
    Cold,
    Warm,
    Unchanged,
}

impl Variant {
    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "cold" => Some(Self::Cold),
            "warm" => Some(Self::Warm),
            "unchanged" => Some(Self::Unchanged),
            _ => None,
        }
    }
}

fn next(state: u32) -> u32 {
    state.wrapping_mul(1103515245).wrapping_add(12345) & 0x7fffffff
}

/// The text of the frame seeded with `seed`, and the length of each run.
pub fn paragraph(seed: u32) -> (String, Vec<usize>) {
    let mut state = seed.wrapping_mul(2654435761).wrapping_add(1);
    let mut text = String::new();
    let mut lens = Vec::with_capacity(RUNS);
    for run in 0..RUNS {
        let start = text.len();
        for word in 0..PER_RUN {
            if word != 0 || run != 0 {
                text.push(' ');
            }
            state = next(state);
            let letters = 2 + state % 8;
            for _ in 0..letters {
                state = next(state);
                text.push((b'a' + (state % 26) as u8) as char);
            }
        }
        lens.push(text.len() - start);
    }
    (text, lens)
}

/// The runs of a paragraph whose runs are `lens` bytes long.
pub fn runs(lens: &[usize]) -> Vec<TextRun> {
    let black: Hsla = rgb(0x000000).into();
    let red: Hsla = rgb(0xb91c1c).into();
    let blue: Hsla = rgb(0x1d4ed8).into();
    lens.iter()
        .enumerate()
        .map(|(index, &len)| {
            let mut face: Font = font(FONT_FAMILY);
            let mut color = black;
            match index % 5 {
                1 => face.weight = FontWeight::BOLD,
                2 => color = red,
                3 => face.style = FontStyle::Italic,
                4 => {
                    face.weight = FontWeight::BOLD;
                    color = blue;
                }
                _ => {}
            }
            TextRun {
                len,
                font: face,
                color,
                background_color: None,
                underline: None,
                strikethrough: None,
            }
        })
        .collect()
}

pub struct ParagraphView {
    text: SharedString,
    runs: Vec<TextRun>,
    width: f32,
    renders: Rc<Cell<usize>>,
}

impl ParagraphView {
    pub fn new(renders: Rc<Cell<usize>>) -> Self {
        let (text, lens) = paragraph(0);
        Self {
            text: text.into(),
            runs: runs(&lens),
            width: WIDTH,
            renders,
        }
    }

    /// Changes what `variant` changes before frame `frame`, and notifies the
    /// view so that it renders again.
    pub fn advance(&mut self, variant: Variant, frame: usize, cx: &mut Context<Self>) {
        match variant {
            Variant::Cold => {
                let (text, lens) = paragraph(frame as u32 + 1);
                self.text = text.into();
                self.runs = runs(&lens);
            }
            Variant::Warm => {
                self.width = if frame % 2 == 0 { OTHER_WIDTH } else { WIDTH };
            }
            Variant::Unchanged => {}
        }
        cx.notify();
    }

    pub fn text(&self) -> (SharedString, Vec<TextRun>, f32) {
        (self.text.clone(), self.runs.clone(), self.width)
    }
}

impl Render for ParagraphView {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        self.renders.set(self.renders.get() + 1);
        div().size_full().child(
            div()
                .w(px(self.width))
                .text_size(px(FONT_SIZE))
                .child(StyledText::new(self.text.clone()).with_runs(self.runs.clone())),
        )
    }
}
