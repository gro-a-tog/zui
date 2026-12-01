//! Opens a window of one scene of `bench/scenes.md` on gpui's Wayland platform,
//! as the benchmark's web pages and zui's windows (`bench/zui/window.zig`) show
//! it at start-up: the small or the large grid, styled and laid out as its
//! `rebuild` variant lays it out, with every version at 0, or the table
//! scrolled to its top. `bench/run-web.sh` measures its start-up, its memory
//! and its idle cost beside theirs.
//!
//! The scene keeps its 1920 by 1080 logical pixels, and the platform of
//! `fit.rs` draws it shrunk to fit the window, as each page's CSS transform
//! does. Once the first frame is up the program prints what the window shows
//! as one line of JSON, with the fields of zui's line (`bench/zui/Report.zig`),
//! then waits in gpui's loop with nothing to do until it is stopped.

use std::rc::Rc;
use std::time::{SystemTime, UNIX_EPOCH};

use gpui::{
    App, Application, Bounds, Entity, Pixels, Size, TitlebarOptions, Window, WindowBounds,
    WindowOptions, point, prelude::*, px, size,
};

use crate::fit::FitPlatform;
use crate::grid::{Counters, Grid, GridView, Variant};
use crate::{SCENE_ACCESS, colors_are, colors_match, fail, json, scene_stats, table};

/// The scenes that the web pages show at start-up.
#[derive(Clone, Copy)]
pub enum Scene {
    GridSmall,
    GridLarge,
    Table,
}

impl Scene {
    /// Reads `<grid-small|grid-large|table>`, the window's one argument.
    pub fn parse(mut args: impl Iterator<Item = String>) -> Option<Self> {
        let scene = match args.next()?.as_str() {
            "grid-small" => Self::GridSmall,
            "grid-large" => Self::GridLarge,
            "table" => Self::Table,
            _ => return None,
        };
        args.next().is_none().then_some(scene)
    }

    fn name(self) -> &'static str {
        match self {
            Self::GridSmall => "grid-small",
            Self::GridLarge => "grid-large",
            Self::Table => "table",
        }
    }
}

/// The size `bench/scenes.md` gives every scene.
fn design() -> Size<Pixels> {
    size(px(1920.), px(1080.))
}

/// Shows `scene` in a window of gpui's Wayland platform until the process is
/// stopped.
pub fn run(scene: Scene) {
    let platform = FitPlatform::new(gpui_platform::current_platform(false), design());
    Application::with_platform(Rc::new(platform)).run(move |cx| match scene {
        Scene::GridSmall => show_grid(cx, scene, Grid::SMALL, "small"),
        Scene::GridLarge => show_grid(cx, scene, Grid::LARGE, "large"),
        Scene::Table => show_table(cx),
    });
}

fn show_grid(cx: &mut App, scene: Scene, grid: Grid, size_name: &'static str) {
    let counters = Rc::new(Counters::default());
    let build =
        move |cx: &mut App| cx.new(|cx| GridView::new(grid, Variant::Rebuild, counters, cx));
    open(
        cx,
        scene,
        build,
        || {},
        move |window, cx, view: &Entity<GridView>, drawn_at| {
            let cell_colors = view.read(cx).cell_colors(cx);
            let stats = scene_stats(window, |quads| colors_match(quads, &cell_colors));
            format!(
                "{{\"kind\":\"startup\",\"lib\":\"gpui\",\"scene\":\"grid\",\"size\":\"{size_name}\",\
             \"variant\":\"rebuild\",\"style\":\"{}\",\"elements\":{},\"quads\":{},\"colors_match\":{},{}}}",
                if grid.is_plain() { "plain" } else { "styled" },
                grid.elements(),
                json(stats.quads),
                json(stats.colors_match),
                shown(window, drawn_at),
            )
        },
    );
}

fn show_table(cx: &mut App) {
    let rows_built = Rc::new(table::RowsBuilt::default());
    let (before, counted) = (rows_built.clone(), rows_built.clone());
    let build = move |cx: &mut App| cx.new(|_| table::TableView::new(rows_built));
    let begin = move || {
        before.take();
    };
    open(
        cx,
        Scene::Table,
        build,
        begin,
        move |window, _, _: &Entity<table::TableView>, drawn_at| {
            // The rows of the table at its top, which the window shows before anything scrolls it.
            let expected = table::painted_colors(0.);
            let stats = scene_stats(window, |quads| colors_are(quads, &expected));
            format!(
                "{{\"kind\":\"startup\",\"lib\":\"gpui\",\"scene\":\"table\",\"rows\":{},\"cells\":{},\
             \"rows_declared\":{},\"quads\":{},\"colors_match\":{},{}}}",
                table::ROWS,
                table::CELLS,
                counted.take(),
                json(stats.quads),
                json(stats.colors_match),
                shown(window, drawn_at),
            )
        },
    );
}

/// Opens the window of `scene` with the view that `build` makes as its root,
/// calls `begin` just before the first frame that reaches the screen draws,
/// and once that frame is up prints the line that `report` writes of it.
/// `report` gets the wall clock in milliseconds at which that frame began to
/// draw. gpui draws once more inside `open_window`, before the compositor has
/// given the window its size, and that frame never reaches the screen.
fn open<V: Render>(
    cx: &mut App,
    scene: Scene,
    build: impl FnOnce(&mut App) -> Entity<V>,
    begin: impl FnOnce() + 'static,
    report: impl FnOnce(&Window, &App, &Entity<V>, f64) -> String + 'static,
) {
    if cx.compositor_name() != "Wayland" {
        fail(format!(
            "expected the Wayland platform, got {:?}",
            cx.compositor_name()
        ));
    }
    let options = WindowOptions {
        window_bounds: Some(WindowBounds::Windowed(Bounds::new(
            point(px(0.), px(0.)),
            design(),
        ))),
        titlebar: Some(TitlebarOptions {
            title: Some(format!("gpui {}", scene.name()).into()),
            ..Default::default()
        }),
        app_id: Some("dev.zui.bench".into()),
        ..Default::default()
    };
    cx.open_window(options, move |window, cx| {
        let view = build(cx);
        let shown = view.clone();
        // gpui runs the callbacks of the next frame before that frame draws, so
        // this one runs just before the first frame on screen, and the one it
        // leaves runs once that frame is up.
        window.on_next_frame(move |window, _| {
            begin();
            let drawn_at = epoch_ms();
            window.on_next_frame(move |window, cx| {
                println!("{}", report(window, cx, &shown, drawn_at));
            });
        });
        view
    })
    .unwrap_or_else(|error| fail(format!("open_window: {error:#}")));
}

/// The fields that every scene's line ends with: the window's size in logical
/// pixels and the device pixels each of them covers, as zui's line gives them,
/// the time at which its first frame began to draw, and how the window read
/// its scene.
fn shown(window: &Window, drawn_at: f64) -> String {
    let viewport = window.viewport_size();
    format!(
        "\"viewport\":[{},{}],\"scale\":{},\"first_frame_epoch_ms\":{drawn_at:.3},\"scene_access\":\"{SCENE_ACCESS}\"",
        f32::from(viewport.width),
        f32::from(viewport.height),
        window.scale_factor(),
    )
}

fn epoch_ms() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0., |since| since.as_secs_f64() * 1000.)
}
