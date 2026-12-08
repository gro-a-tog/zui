//! Opens the small grid of `bench/scenes.md` on gpui's Wayland platform, styled
//! and with an entity for each row as its `one-cell` variant lays it out, and
//! changes one cell at each click of the pointer's left button: the next cell
//! in order takes its next version, and so its next color. zui's window of the
//! same scene is `bench/zui/click.zig`, and `bench/latency.py` times the time
//! from the release of a button to the frame that shows the change reaching
//! the screen on both.
//!
//! The scene keeps its 1920 by 1080 logical pixels, and the platform of
//! `fit.rs` draws it shrunk to fit the window, as `window.rs` does. Once the
//! first frame is up the program prints `ready` on a line of its own, then
//! waits in gpui's loop until it is stopped.

use std::rc::Rc;

use gpui::{
    App, Application, Bounds, Context, Entity, IntoElement, Render, TitlebarOptions, Window,
    WindowBounds, WindowOptions, div, point, prelude::*, px, size,
};

use crate::fail;
use crate::fit::FitPlatform;
use crate::grid::{Counters, Grid, GridView, Variant};

/// The root: the grid, and a click anywhere on it changes the next cell.
struct Clicks {
    grid: Entity<GridView>,
    clicks: usize,
}

impl Render for Clicks {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .id("clicks")
            .size_full()
            .on_click(cx.listener(|this, _, _, cx| {
                this.clicks += 1;
                let clicks = this.clicks;
                this.grid.update(cx, |grid, cx| grid.advance(clicks, cx));
            }))
            .child(self.grid.clone())
    }
}

/// Shows the scene in a window of gpui's Wayland platform until the process is
/// stopped.
pub fn run() {
    let design = size(px(1920.), px(1080.));
    let platform = FitPlatform::new(gpui_platform::current_platform(false), design);
    Application::with_platform(Rc::new(platform)).run(move |cx: &mut App| {
        if cx.compositor_name() != "Wayland" {
            fail(format!(
                "expected the Wayland platform, got {:?}",
                cx.compositor_name()
            ));
        }
        let options = WindowOptions {
            window_bounds: Some(WindowBounds::Windowed(Bounds::new(
                point(px(0.), px(0.)),
                design,
            ))),
            titlebar: Some(TitlebarOptions {
                title: Some("gpui click".into()),
                ..Default::default()
            }),
            app_id: Some("dev.zui.bench".into()),
            ..Default::default()
        };
        cx.open_window(options, |window, cx| {
            let counters = Rc::new(Counters::default());
            let grid = cx.new(|cx| GridView::new(Grid::SMALL, Variant::OneCell, counters, cx));
            // gpui draws once inside `open_window`, before the compositor has
            // given the window its size, so the frame on screen is the next.
            window.on_next_frame(|window, _| {
                window.on_next_frame(|_, _| println!("ready"));
            });
            cx.new(|_| Clicks { grid, clicks: 0 })
        })
        .unwrap_or_else(|error| fail(format!("open_window: {error:#}")));
    });
}
