mod grid;

use std::fmt::Display;
use std::process::exit;
use std::rc::Rc;
use std::time::Instant;

use gpui::{
    AnyWindowHandle, App, Bounds, Entity, PlatformInput, ScrollDelta, ScrollEvent, Window,
    WindowBounds, WindowOptions, font, point, prelude::*, px, size,
};
use grid::{Counters, FONT_FAMILY, Grid, GridView, SCROLL_POINT, Scroller, Style, Variant};

const USAGE: &str = "usage: gpui-bench <small|large> <rebuild|one-cell|text|scroll> <frames> <warmup> [styled|plain]\n\
                     text is defined for small only";

struct Args {
    size: String,
    grid: Grid,
    variant_name: String,
    variant: Variant,
    frames: usize,
    warmup: usize,
    style_name: String,
}

impl Args {
    fn parse(mut args: impl Iterator<Item = String>) -> Option<Self> {
        let size = args.next()?;
        let grid = match size.as_str() {
            "small" => Grid::SMALL,
            "large" => Grid::LARGE,
            _ => return None,
        };
        let variant_name = args.next()?;
        let variant = match variant_name.as_str() {
            "rebuild" => Variant::Rebuild,
            "one-cell" => Variant::OneCell,
            "text" if size == "small" => Variant::Text,
            "scroll" => Variant::Scroll,
            _ => return None,
        };
        let frames = args.next()?.parse().ok().filter(|&frames| frames > 0)?;
        let warmup = args.next()?.parse().ok()?;
        let style_name = args.next().unwrap_or("styled".into());
        let style = match style_name.as_str() {
            "styled" => Style::Styled,
            "plain" => Style::Plain,
            _ => return None,
        };
        args.next().is_none().then_some(Self {
            size,
            grid: grid.with_style(style),
            variant_name,
            variant,
            frames,
            warmup,
            style_name,
        })
    }
}

#[derive(Default)]
struct SceneStats {
    quads: Option<usize>,
    colors_match: Option<bool>,
    glyph_sprites: Option<usize>,
}

#[cfg(any(feature = "scene-stats", feature = "scene-census"))]
fn colors_match(quads: &[gpui::Quad], cell_colors: &[u32]) -> bool {
    use std::collections::HashSet;

    let bits = |color: gpui::Hsla| [color.h, color.s, color.l, color.a].map(f32::to_bits);
    let expected: HashSet<_> = cell_colors
        .iter()
        .chain([&grid::ROW_BACKGROUND])
        .map(|&color| bits(gpui::rgb(color).into()))
        .collect();
    let painted: HashSet<_> = quads
        .iter()
        .filter_map(|quad| quad.background.as_solid())
        .filter(|color| color.a > 0.)
        .map(bits)
        .collect();
    painted == expected
}

#[cfg(feature = "scene-census")]
const SCENE_ACCESS: &str = "bench-support";
#[cfg(feature = "scene-census")]
fn scene_stats(window: &Window, cell_colors: &[u32]) -> SceneStats {
    let scene = window.rendered_scene();
    SceneStats {
        quads: Some(scene.quads.len()),
        colors_match: Some(colors_match(&scene.quads, cell_colors)),
        glyph_sprites: Some(scene.monochrome_sprites.len() + scene.subpixel_sprites.len()),
    }
}

#[cfg(all(feature = "scene-stats", not(feature = "scene-census")))]
const SCENE_ACCESS: &str = "test-support";
#[cfg(all(feature = "scene-stats", not(feature = "scene-census")))]
fn scene_stats(window: &Window, cell_colors: &[u32]) -> SceneStats {
    let quads = window.painted_quads();
    SceneStats {
        quads: Some(quads.len()),
        colors_match: Some(colors_match(&quads, cell_colors)),
        glyph_sprites: None,
    }
}

#[cfg(not(any(feature = "scene-stats", feature = "scene-census")))]
const SCENE_ACCESS: &str = "none";
#[cfg(not(any(feature = "scene-stats", feature = "scene-census")))]
fn scene_stats(_window: &Window, _cell_colors: &[u32]) -> SceneStats {
    SceneStats::default()
}

fn percentile(sorted: &[u64], percent: usize) -> u64 {
    sorted[(sorted.len() * percent).div_ceil(100).max(1) - 1]
}

fn json<T: Display>(value: Option<T>) -> String {
    value.map_or("null".into(), |value| value.to_string())
}

// gpui's offset grows negative as the content moves up, so a turn that
// scrolls down carries a negative delta.
fn wheel(down: f32) -> PlatformInput {
    PlatformInput::Scroll(ScrollEvent {
        position: SCROLL_POINT,
        delta: ScrollDelta::Pixels(point(px(0.), px(-down))),
        ..Default::default()
    })
}

fn fail(message: impl Display) -> ! {
    eprintln!("gpui-bench: {message}");
    exit(1)
}

fn run(args: Args, cx: &mut App) {
    if cx.compositor_name() != "headless" {
        fail(format!(
            "expected the headless platform, got {:?}",
            cx.compositor_name()
        ));
    }

    let counters = Rc::new(Counters::default());
    let viewport = size(px(1920.), px(1080.));
    let mut view: Option<Entity<GridView>> = None;
    let window: AnyWindowHandle = cx
        .open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::new(
                    point(px(0.), px(0.)),
                    viewport,
                ))),
                ..Default::default()
            },
            |_, cx| {
                view.insert(
                    cx.new(|cx| GridView::new(args.grid, args.variant, counters.clone(), cx)),
                )
                .clone()
            },
        )
        .unwrap_or_else(|error| fail(format!("open_window: {error:#}")))
        .into();
    let view = view.unwrap();
    counters.take();
    cx.update_window(window, |_, window, _| {
        if window.viewport_size() != viewport || window.scale_factor() != 1. {
            fail(format!(
                "expected 1920x1080 at scale 1, got {:?} at scale {}",
                window.viewport_size(),
                window.scale_factor()
            ));
        }
    })
    .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));

    let mut draw_ns = Vec::with_capacity(args.frames);
    let mut clear_ns = Vec::with_capacity(args.frames);
    let mut per_frame: Option<[usize; 3]> = None;
    let mut stats = SceneStats::default();
    let mut font_family = None;
    let mut scroller = Scroller::new(args.grid);

    for frame in 0..args.warmup + args.frames {
        let turn = (args.variant == Variant::Scroll).then(|| wheel(scroller.next()));
        cx.update_window(window, |_, window, cx| {
            view.update(cx, |view, cx| view.advance(frame, cx));

            let start = Instant::now();
            if let Some(turn) = turn {
                window.dispatch_event(turn, cx);
            }
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let counts = counters.take();
            if frame < args.warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
            if *per_frame.get_or_insert(counts) != counts {
                fail(format!(
                    "render counts changed between measured frames: {per_frame:?} then {counts:?}"
                ));
            }
            if frame + 1 == args.warmup + args.frames {
                let (rows, cell_colors) = view.read(cx).painted(cx);
                stats = scene_stats(window, &cell_colors);
                if let Some(quads) = stats.quads
                    && args.grid.is_plain()
                    && quads != rows + cell_colors.len()
                {
                    fail(format!(
                        "the scene holds {quads} quads, not {rows} rows and {} cells",
                        cell_colors.len()
                    ));
                }
                if args.variant == Variant::Text {
                    let text_system = window.text_system();
                    let font_id = text_system.resolve_font(&font(FONT_FAMILY));
                    font_family = text_system
                        .get_font_for_id(font_id)
                        .map(|font| format!("\"{}\"", font.family));
                }
            }
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    if let Some(handle) = view.read(cx).scroll_handle() {
        // The rows moved up by as much as the wheel scrolled them.
        let (offset, limit) = (handle.offset().y, handle.max_offset().y);
        if offset != px(-scroller.offset()) || limit != px(scroller.limit()) {
            fail(format!(
                "the grid is scrolled to {offset:?} of {limit:?}, not {} of {}",
                scroller.offset(),
                scroller.limit()
            ));
        }
    }

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    let [root_renders, row_renders, cells_built] = per_frame.unwrap();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"grid\",\"size\":\"{}\",\"variant\":\"{}\",\"style\":\"{}\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"elements\":{},\"quads\":{},\"colors_match\":{},\"glyph_sprites\":{},\
         \"root_renders_per_frame\":{},\"rows_rendered_per_frame\":{},\"cells_built_per_frame\":{},\
         \"arena_clear_median_ns\":{},\"font\":{},\"scene_access\":\"{}\"}}",
        args.size,
        args.variant_name,
        args.style_name,
        args.frames,
        args.warmup,
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        args.grid.elements() + usize::from(args.variant == Variant::Scroll),
        json(stats.quads),
        json(stats.colors_match),
        json(stats.glyph_sprites),
        root_renders,
        json((args.variant == Variant::OneCell).then_some(row_renders)),
        cells_built,
        percentile(&clear_ns, 50),
        json(font_family),
        SCENE_ACCESS,
    );
    // calloop clears its stop flag when the loop starts, so `cx.quit()` here would be lost.
    exit(0)
}

fn main() {
    let Some(args) = Args::parse(std::env::args().skip(1)) else {
        fail(USAGE)
    };
    gpui_platform::headless().run(move |cx| run(args, cx));
}
