mod blocks;
mod click;
mod fit;
mod gradients;
mod grid;
mod light;
mod notes;
mod paragraph;
mod pictures;
mod seek;
mod table;
mod window;

use std::fmt::Display;
use std::process::exit;
use std::rc::Rc;
use std::time::Instant;

use gpui::{
    AnyWindowHandle, App, Bounds, Entity, MouseMoveEvent, PlatformInput, ScrollDelta, ScrollEvent,
    Window, WindowBounds, WindowOptions, font, point, prelude::*, px, size,
};
use grid::{Counters, FONT_FAMILY, Grid, GridView, SCROLL_POINT, Scroller, Style, Variant};

const USAGE: &str = "usage: gpui-bench <small|large> <rebuild|one-cell|text|scroll> <frames> <warmup> [styled|plain]\n\
                     \x20      gpui-bench table <frames> <warmup>\n\
                     \x20      gpui-bench paragraph <cold|warm|unchanged> <frames> <warmup>\n\
                     \x20      gpui-bench gradients <frames> <warmup>\n\
                     \x20      gpui-bench light <frames> <warmup>\n\
                     \x20      gpui-bench pictures <frames> <warmup> [<pictures> <side> <frames of each>]\n\
                     \x20      gpui-bench seek <glide|step|transform|paused> <depth> <frames> <warmup>\n\
                     \x20      gpui-bench blocks <frames> <warmup>\n\
                     \x20      gpui-bench window <grid-small|grid-large|table>\n\
                     \x20      gpui-bench click\n\
                     \x20      gpui-bench notes <startup|edits | search|select|edit <frames> <warmup>>\n\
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
fn scene_stats(window: &Window, check: impl Fn(&[gpui::Quad]) -> bool) -> SceneStats {
    let scene = window.rendered_scene();
    SceneStats {
        quads: Some(scene.quads.len()),
        colors_match: Some(check(&scene.quads)),
        glyph_sprites: Some(scene.monochrome_sprites.len() + scene.subpixel_sprites.len()),
    }
}

#[cfg(all(feature = "scene-stats", not(feature = "scene-census")))]
const SCENE_ACCESS: &str = "test-support";
#[cfg(all(feature = "scene-stats", not(feature = "scene-census")))]
fn scene_stats(window: &Window, check: impl Fn(&[gpui::Quad]) -> bool) -> SceneStats {
    let quads = window.painted_quads();
    SceneStats {
        quads: Some(quads.len()),
        colors_match: Some(check(&quads)),
        glyph_sprites: None,
    }
}

#[cfg(not(any(feature = "scene-stats", feature = "scene-census")))]
const SCENE_ACCESS: &str = "none";
#[cfg(not(any(feature = "scene-stats", feature = "scene-census")))]
fn scene_stats(_window: &Window, _check: impl Fn(&[gpui::Quad]) -> bool) -> SceneStats {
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

/// Opens the 1920 by 1080 window of every scene on the headless platform,
/// with the view that `build` makes as its root.
fn open<V: Render>(
    cx: &mut App,
    build: impl FnOnce(&mut App) -> Entity<V>,
) -> (AnyWindowHandle, Entity<V>) {
    if cx.compositor_name() != "headless" {
        fail(format!(
            "expected the headless platform, got {:?}",
            cx.compositor_name()
        ));
    }

    let viewport = size(px(1920.), px(1080.));
    let mut view: Option<Entity<V>> = None;
    let window: AnyWindowHandle = cx
        .open_window(
            WindowOptions {
                window_bounds: Some(WindowBounds::Windowed(Bounds::new(
                    point(px(0.), px(0.)),
                    viewport,
                ))),
                ..Default::default()
            },
            |_, cx| view.insert(build(cx)).clone(),
        )
        .unwrap_or_else(|error| fail(format!("open_window: {error:#}")))
        .into();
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
    (window, view.unwrap())
}

fn run(args: Args, cx: &mut App) {
    let counters = Rc::new(Counters::default());
    let (window, view) = open(cx, |cx| {
        cx.new(|cx| GridView::new(args.grid, args.variant, counters.clone(), cx))
    });
    counters.take();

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
                stats = scene_stats(window, |quads| colors_match(quads, &cell_colors));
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

/// Whether `quads` hold exactly the solid colors of `expected`, one quad for
/// each entry and no other quad that paints.
fn colors_are(quads: &[gpui::Quad], expected: &[u32]) -> bool {
    let bits = |color: gpui::Hsla| [color.h, color.s, color.l, color.a].map(f32::to_bits);
    let mut want: Vec<_> = expected
        .iter()
        .map(|&color| bits(gpui::rgb(color).into()))
        .collect();
    let mut painted: Vec<_> = quads
        .iter()
        .filter_map(|quad| quad.background.as_solid())
        .filter(|color| color.a > 0.)
        .map(bits)
        .collect();
    want.sort_unstable();
    painted.sort_unstable();
    painted == want
}

/// Times the table scene of `scenes.md`. gpui's `uniform_list` builds the rows
/// that reach into its bounds and no more, so it has no margin to stay inside,
/// and every frame is of one kind.
fn run_table(frames: usize, warmup: usize, cx: &mut App) {
    let rows_built = Rc::new(table::RowsBuilt::default());
    let (window, view) = open(cx, |cx| {
        cx.new(|_| table::TableView::new(rows_built.clone()))
    });
    rows_built.take();

    let mut draw_ns = Vec::with_capacity(frames);
    let mut clear_ns = Vec::with_capacity(frames);
    let mut built = (usize::MAX, 0);
    let mut stats = SceneStats::default();
    let mut scroller = table::Scroller::new();

    for frame in 0..warmup + frames {
        let turn = PlatformInput::Scroll(ScrollEvent {
            position: table::SCROLL_POINT,
            delta: ScrollDelta::Pixels(point(px(0.), px(-scroller.next()))),
            ..Default::default()
        });
        cx.update_window(window, |_, window, cx| {
            let start = Instant::now();
            window.dispatch_event(turn, cx);
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            // `uniform_list` builds its first row twice more each frame, to
            // measure the height of every row in layout and again in prepaint.
            let rows = rows_built.take();
            let shows = table::rows_that_show(scroller.offset()).len();
            if rows != shows + 2 {
                fail(format!(
                    "frame {frame} built {rows} rows, not the {shows} that show and two to measure"
                ));
            }
            if frame < warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
            built = (built.0.min(rows), built.1.max(rows));
            if frame + 1 == warmup + frames {
                let expected = table::painted_colors(scroller.offset());
                stats = scene_stats(window, |quads| colors_are(quads, &expected));
                if let Some(quads) = stats.quads
                    && quads != expected.len()
                {
                    fail(format!(
                        "the scene holds {quads} quads, not six for each of the {} rows that show",
                        expected.len() / 6
                    ));
                }
            }
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    // The rows moved up by as much as the wheel scrolled them.
    let offset = view.read(cx).offset();
    if offset != px(scroller.offset()) {
        fail(format!(
            "the table is scrolled to {offset:?}, not {}",
            scroller.offset()
        ));
    }

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"table\",\"rows\":{},\"cells\":{},\"frames\":{},\"warmup\":{},\"offset\":{},\
         \"margin\":\"none\",\"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"quads\":{},\"colors_match\":{},\"rows_built_least\":{},\"rows_built_most\":{},\
         \"arena_clear_median_ns\":{},\"scene_access\":\"{}\"}}",
        table::ROWS,
        table::CELLS,
        frames,
        warmup,
        scroller.offset(),
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        json(stats.quads),
        json(stats.colors_match),
        built.0,
        built.1,
        percentile(&clear_ns, 50),
        SCENE_ACCESS,
    );
    exit(0)
}

/// Times the paragraph scene of `scenes.md`: each frame changes what the
/// variant changes, notifies the view, and draws.
fn run_paragraph(variant_name: String, variant: paragraph::Variant, frames: usize, warmup: usize, cx: &mut App) {
    let renders = Rc::new(std::cell::Cell::new(0));
    let (window, view) = open(cx, |cx| cx.new(|_| paragraph::ParagraphView::new(renders.clone())));
    renders.set(0);

    let mut draw_ns = Vec::with_capacity(frames);
    let mut clear_ns = Vec::with_capacity(frames);
    let mut stats = SceneStats::default();
    let mut lines = 0;

    for frame in 0..warmup + frames {
        cx.update_window(window, |_, window, cx| {
            view.update(cx, |view, cx| view.advance(variant, frame, cx));

            let start = Instant::now();
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let rendered = renders.replace(0);
            if rendered != 1 {
                fail(format!("frame {frame} rendered the view {rendered} times, not once"));
            }
            if frame < warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
            if frame + 1 == warmup + frames {
                stats = scene_stats(window, |quads| quads.is_empty());
                let (text, runs, width) = view.read(cx).text();
                let shaped = window
                    .text_system()
                    .shape_text(text, px(paragraph::FONT_SIZE), &runs, Some(px(width)), None)
                    .unwrap_or_else(|error| fail(format!("shape_text: {error:#}")));
                lines = shaped.iter().map(|line| line.wrap_boundaries().len() + 1).sum::<usize>();
            }
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"paragraph\",\"size\":\"-\",\"variant\":\"{}\",\"style\":\"-\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"runs\":{},\"words\":{},\"lines\":{},\"quads\":{},\"colors_match\":{},\"glyph_sprites\":{},\
         \"arena_clear_median_ns\":{},\"font\":\"{}\",\"scene_access\":\"{}\"}}",
        variant_name,
        frames,
        warmup,
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        paragraph::RUNS,
        paragraph::RUNS * paragraph::PER_RUN,
        lines,
        json(stats.glyph_sprites),
        json(stats.colors_match),
        json(stats.glyph_sprites),
        percentile(&clear_ns, 50),
        FONT_FAMILY,
        SCENE_ACCESS,
    );
    exit(0)
}

/// Times the gradients scene of `scenes.md`: each frame sets the radius of
/// the frame, notifies the view, and draws, so that the view renders its
/// hundred dots again with the stop of each gradient moved.
fn run_gradients(frames: usize, warmup: usize, cx: &mut App) {
    let renders = Rc::new(std::cell::Cell::new(0));
    let (window, view) = open(cx, |cx| cx.new(|_| gradients::GradientsView::new(renders.clone())));
    renders.set(0);

    let mut draw_ns = Vec::with_capacity(frames);
    let mut clear_ns = Vec::with_capacity(frames);
    let mut stats = SceneStats::default();

    for frame in 0..warmup + frames {
        cx.update_window(window, |_, window, cx| {
            view.update(cx, |view, cx| view.advance(frame + 1, cx));

            let start = Instant::now();
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let rendered = renders.replace(0);
            if rendered != 1 {
                fail(format!("frame {frame} rendered the view {rendered} times, not once"));
            }
            if frame < warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
            if frame + 1 == warmup + frames {
                let radius = gradients::radius_at(frame + 1);
                stats = scene_stats(window, |quads| {
                    quads.len() == gradients::DOTS
                        && quads.iter().enumerate().all(|(dot, quad)| {
                            quad.background == gradients::background(gradients::TINTS[dot % gradients::TINTS.len()], radius)
                        })
                });
            }
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    let radius = view.read(cx).radius();
    if radius != gradients::radius_at(warmup + frames) {
        fail(format!(
            "the dots show a radius of {radius}, not {}",
            gradients::radius_at(warmup + frames)
        ));
    }

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"gradients\",\"size\":\"-\",\"variant\":\"radius\",\"style\":\"-\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"elements\":{},\"radius\":{},\"quads\":{},\"radius_matches\":{},\
         \"arena_clear_median_ns\":{},\"scene_access\":\"{}\"}}",
        frames,
        warmup,
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        1 + gradients::DOTS,
        radius,
        json(stats.quads),
        json(stats.colors_match),
        percentile(&clear_ns, 50),
        SCENE_ACCESS,
    );
    exit(0)
}

/// Times the light scene of `scenes.md`: each frame moves the pointer over
/// the card, whose view hears it and renders again, and draws.
fn run_light(frames: usize, warmup: usize, cx: &mut App) {
    let renders = Rc::new(std::cell::Cell::new(0));
    let (window, _) = open(cx, |cx| cx.new(|_| light::LightView::new(renders.clone())));
    renders.set(0);

    let mut draw_ns = Vec::with_capacity(frames);
    let mut clear_ns = Vec::with_capacity(frames);
    let mut stats = SceneStats::default();

    for frame in 0..warmup + frames {
        let position = light::pointer_at(frame + 1);
        let moved = PlatformInput::MouseMove(MouseMoveEvent {
            position,
            ..Default::default()
        });
        cx.update_window(window, |_, window, cx| {
            let start = Instant::now();
            window.dispatch_event(moved, cx);
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let rendered = renders.replace(0);
            if rendered != 1 {
                fail(format!("frame {frame} rendered the view {rendered} times, not once"));
            }
            if frame < warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
            if frame + 1 == warmup + frames {
                stats = scene_stats(window, |quads| {
                    quads.iter().any(|quad| quad.background == light::background(position))
                });
            }
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"light\",\"size\":\"-\",\"variant\":\"pointer\",\"style\":\"-\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"elements\":{},\"quads\":{},\"light_matches\":{},\
         \"arena_clear_median_ns\":{},\"scene_access\":\"{}\"}}",
        frames,
        warmup,
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        2 + light::BARS,
        json(stats.quads),
        json(stats.colors_match),
        percentile(&clear_ns, 50),
        SCENE_ACCESS,
    );
    exit(0)
}

/// Times the pictures scene of `scenes.md`: each frame sets the number of
/// the frame that every picture shows, notifies the view, and draws, so
/// that the view renders its pictures again, each with its next frame.
fn run_pictures(shape: pictures::Shape, frames: usize, warmup: usize, cx: &mut App) {
    let renders = Rc::new(std::cell::Cell::new(0));
    let (window, view) = open(cx, |cx| cx.new(|_| pictures::PicturesView::new(shape, renders.clone())));
    cx.update_window(window, |_, window, cx| window.draw(cx).clear(cx))
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    renders.set(0);

    let mut draw_ns = Vec::with_capacity(frames);
    let mut clear_ns = Vec::with_capacity(frames);

    for frame in 0..warmup + frames {
        cx.update_window(window, |_, window, cx| {
            view.update(cx, |view, cx| view.advance(frame + 1, cx));

            let start = Instant::now();
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let rendered = renders.replace(0);
            if rendered != 1 {
                fail(format!("frame {frame} rendered the view {rendered} times, not once"));
            }
            if frame < warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    let shown = view.read(cx).frame();
    let expected = (warmup + frames) % shape.frames;
    if shown != expected {
        fail(format!("the pictures show frame {shown}, not {expected}"));
    }

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"pictures\",\"size\":\"{}x{}x{}\",\"variant\":\"advance\",\"style\":\"-\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"elements\":{},\"frame\":{},\"frames_match\":true,\"frame_bytes\":{},\"peak_rss_kb\":{},\
         \"arena_clear_median_ns\":{},\"scene_access\":\"{}\"}}",
        shape.pictures,
        shape.side,
        shape.frames,
        frames,
        warmup,
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        1 + shape.pictures,
        shown,
        shape.pictures * shape.frames * (shape.side as usize) * (shape.side as usize) * 4,
        json(peak_rss_kb()),
        percentile(&clear_ns, 50),
        SCENE_ACCESS,
    );
    exit(0)
}

/// Times the seek scene of `scenes.md`: each frame sets the place of the
/// frame in the player's view, notifies it, and draws, so that every view
/// on the path renders again and the seek bar's fill takes the place's
/// share of its track. The frames at which the place turns a second, which
/// shape the new time, are counted apart, as zui's side counts them.
fn run_seek(depth: usize, frames: usize, warmup: usize, cx: &mut App) {
    let renders = Rc::new(std::cell::Cell::new(0));
    let mut built = None;
    let (window, _root) = open(cx, |cx| {
        let (root, player) = seek::build(depth, renders.clone(), cx);
        built = Some(player);
        root
    });
    let player = built.unwrap();
    cx.update_window(window, |_, window, cx| window.draw(cx).clear(cx))
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    renders.set(0);

    let mut between_ns = Vec::with_capacity(frames);
    let mut turn_ns = Vec::new();
    let mut clear_ns = Vec::with_capacity(frames);
    let mut stats = SceneStats::default();
    let share = std::cell::Cell::new(None);

    for frame in 0..warmup + frames {
        cx.update_window(window, |_, window, cx| {
            player.update(cx, |view, cx| view.advance(frame + 1, cx));

            let start = Instant::now();
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let rendered = renders.replace(0);
            if rendered != depth + 1 {
                fail(format!("frame {frame} rendered {rendered} views, not {}", depth + 1));
            }
            if frame < warmup {
                return;
            }
            let is_turn = seek::place_at(frame + 1).floor() != seek::place_at(frame).floor();
            if is_turn {
                turn_ns.push((drawn - start).as_nanos() as u64);
            } else {
                between_ns.push((drawn - start).as_nanos() as u64);
            }
            clear_ns.push((cleared - drawn).as_nanos() as u64);
            if frame + 1 == warmup + frames {
                let expected = seek::place_at(frame + 1) / seek::SECONDS;
                stats = scene_stats(window, |quads| {
                    let shown = seek::bar_share(quads);
                    share.set(shown);
                    shown.is_some_and(|shown| (shown - expected).abs() <= 0.002)
                });
            }
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    let place = player.read(cx).place();
    if place != seek::place_at(warmup + frames) {
        fail(format!("the player is at {place} s, not {}", seek::place_at(warmup + frames)));
    }
    if stats.colors_match == Some(false) {
        fail(format!("the seek bar shows {:?} of its track, not {}", share.get(), place / seek::SECONDS));
    }

    between_ns.sort_unstable();
    turn_ns.sort_unstable();
    clear_ns.sort_unstable();
    let turn_median = if turn_ns.is_empty() { None } else { Some(percentile(&turn_ns, 50)) };
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"seek\",\"size\":\"{}\",\"variant\":\"glide\",\"style\":\"-\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"elements\":{},\"views\":{},\"quads\":{},\"rows_rendered_per_frame\":{},\
         \"turn_frames\":{},\"turn_median_ns\":{},\
         \"place\":{},\"bar\":{},\"bar_matches\":{},\
         \"arena_clear_median_ns\":{},\"scene_access\":\"{}\"}}",
        depth,
        frames,
        warmup,
        percentile(&between_ns, 50),
        percentile(&between_ns, 10),
        percentile(&between_ns, 90),
        between_ns[0],
        between_ns[between_ns.len() - 1],
        depth * seek::LAYER_ELEMENTS + seek::PLAYER_ELEMENTS,
        depth + 1,
        json(stats.quads),
        depth + 1,
        turn_ns.len(),
        json(turn_median),
        place,
        json(share.get()),
        json(stats.colors_match),
        percentile(&clear_ns, 50),
        SCENE_ACCESS,
    );
    exit(0)
}

/// Reads `<glide|transform|paused> <depth> <frames> <warmup>`, the seek
/// scene's arguments. Only `glide` has a gpui side: gpui moves no div by a
/// transform and reads no sheet, and an app whose bar steps or whose video
/// is paused draws no frame between two turns of a second, so the other
/// three exit with the code of a variant that is not implemented.
fn parse_seek(mut args: impl Iterator<Item = String>) -> Option<(String, usize, usize, usize)> {
    let variant = args.next()?;
    if !matches!(variant.as_str(), "glide" | "step" | "transform" | "paused") {
        return None;
    }
    let depth = args.next()?.parse().ok().filter(|&depth| (1..=64).contains(&depth))?;
    let frames = args.next()?.parse().ok().filter(|&frames| frames > 0)?;
    let warmup = args.next()?.parse().ok()?;
    if (warmup + frames) / seek::RATE >= seek::SECONDS as usize {
        return None;
    }
    args.next().is_none().then_some((variant, depth, frames, warmup))
}

/// Times the blocks scene of `scenes.md`: each frame sets the width of the
/// container, notifies the view, and draws, so that the view renders its
/// thousand blocks again and Taffy lays them out as blocks in the new
/// width. One more frame after the measured ones, in the last one's width,
/// keeps where the blocks went, which the measured frames do not.
fn run_blocks(frames: usize, warmup: usize, cx: &mut App) {
    let renders = Rc::new(std::cell::Cell::new(0));
    let (window, view) = open(cx, |cx| cx.new(|_| blocks::BlocksView::new(renders.clone())));
    renders.set(0);

    let mut draw_ns = Vec::with_capacity(frames);
    let mut clear_ns = Vec::with_capacity(frames);

    for frame in 0..warmup + frames {
        cx.update_window(window, |_, window, cx| {
            view.update(cx, |view, cx| view.advance(frame + 1, cx));

            let start = Instant::now();
            let arena = window.draw(cx);
            let drawn = Instant::now();
            arena.clear(cx);
            let cleared = Instant::now();

            let rendered = renders.replace(0);
            if rendered != 1 {
                fail(format!("frame {frame} rendered the view {rendered} times, not once"));
            }
            if frame < warmup {
                return;
            }
            draw_ns.push((drawn - start).as_nanos() as u64);
            clear_ns.push((cleared - drawn).as_nanos() as u64);
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    }

    let width = view.read(cx).width();
    if width != blocks::width_at(warmup + frames) {
        fail(format!("the container is {width} wide, not {}", blocks::width_at(warmup + frames)));
    }
    let placed = cx
        .update_window(window, |_, window, cx| {
            let placed = view.update(cx, |view, cx| view.watch(cx));
            window.draw(cx).clear(cx);
            placed
        })
        .unwrap_or_else(|error| fail(format!("update_window: {error:#}")));
    let places_match = blocks::places_match(&placed.borrow(), width);

    draw_ns.sort_unstable();
    clear_ns.sort_unstable();
    println!(
        "{{\"lib\":\"gpui\",\"scene\":\"blocks\",\"size\":\"-\",\"variant\":\"resize\",\"style\":\"-\",\"frames\":{},\"warmup\":{},\
         \"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\
         \"elements\":{},\"width\":{},\"places_match\":{},\
         \"arena_clear_median_ns\":{},\"scene_access\":\"{}\"}}",
        frames,
        warmup,
        percentile(&draw_ns, 50),
        percentile(&draw_ns, 10),
        percentile(&draw_ns, 90),
        draw_ns[0],
        draw_ns[draw_ns.len() - 1],
        1 + blocks::COUNT,
        width,
        places_match,
        percentile(&clear_ns, 50),
        SCENE_ACCESS,
    );
    exit(0)
}

/// The most memory the process has held, in kibibytes, from the `VmHWM`
/// line of `/proc/self/status`.
fn peak_rss_kb() -> Option<u64> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    let line = status.lines().find(|line| line.starts_with("VmHWM:"))?;
    line.split_whitespace().nth(1)?.parse().ok()
}

/// Reads `<frames> <warmup> [<pictures> <side> <frames of each>]`, the
/// pictures scene's arguments.
fn parse_pictures(mut args: impl Iterator<Item = String>) -> Option<(pictures::Shape, usize, usize)> {
    let frames = args.next()?.parse().ok().filter(|&frames| frames > 0)?;
    let warmup = args.next()?.parse().ok()?;
    let mut shape = pictures::Shape::default();
    if let Some(count) = args.next() {
        shape.pictures = count.parse().ok().filter(|&count| count > 0)?;
        shape.side = args.next()?.parse().ok().filter(|&side| side > 0)?;
        shape.frames = args.next()?.parse().ok().filter(|&each| each > 1)?;
    }
    args.next().is_none().then_some((shape, frames, warmup))
}

/// Reads `paragraph <cold|warm|unchanged> <frames> <warmup>`, the paragraph
/// scene's arguments.
fn parse_paragraph(mut args: impl Iterator<Item = String>) -> Option<(String, paragraph::Variant, usize, usize)> {
    let name = args.next()?;
    let variant = paragraph::Variant::parse(&name)?;
    let frames = args.next()?.parse().ok().filter(|&frames| frames > 0)?;
    let warmup = args.next()?.parse().ok()?;
    args.next().is_none().then_some((name, variant, frames, warmup))
}

/// Reads `<frames> <warmup>`, the arguments of the table scene, of the
/// gradients scene, of the light scene and of the blocks scene.
fn parse_table(mut args: impl Iterator<Item = String>) -> Option<(usize, usize)> {
    let frames = args.next()?.parse().ok().filter(|&frames| frames > 0)?;
    let warmup = args.next()?.parse().ok()?;
    args.next().is_none().then_some((frames, warmup))
}

fn main() {
    let mut args = std::env::args().skip(1).peekable();
    if args.peek().map(String::as_str) == Some("notes") {
        let Some(mode) = notes::Mode::parse(args.skip(1)) else {
            fail(USAGE)
        };
        notes::run(mode);
        return;
    }
    if args.peek().map(String::as_str) == Some("click") {
        if args.nth(1).is_some() {
            fail(USAGE)
        }
        click::run();
        return;
    }
    if args.peek().map(String::as_str) == Some("window") {
        let Some(scene) = window::Scene::parse(args.skip(1)) else {
            fail(USAGE)
        };
        window::run(scene);
        return;
    }
    if args.peek().map(String::as_str) == Some("table") {
        let Some((frames, warmup)) = parse_table(args.skip(1)) else {
            fail(USAGE)
        };
        gpui_platform::headless().run(move |cx| run_table(frames, warmup, cx));
        return;
    }
    if args.peek().map(String::as_str) == Some("gradients") {
        let Some((frames, warmup)) = parse_table(args.skip(1)) else {
            fail(USAGE)
        };
        gpui_platform::headless().run(move |cx| run_gradients(frames, warmup, cx));
        return;
    }
    if args.peek().map(String::as_str) == Some("light") {
        let Some((frames, warmup)) = parse_table(args.skip(1)) else {
            fail(USAGE)
        };
        gpui_platform::headless().run(move |cx| run_light(frames, warmup, cx));
        return;
    }
    if args.peek().map(String::as_str) == Some("blocks") {
        let Some((frames, warmup)) = parse_table(args.skip(1)) else {
            fail(USAGE)
        };
        gpui_platform::headless().run(move |cx| run_blocks(frames, warmup, cx));
        return;
    }
    if args.peek().map(String::as_str) == Some("pictures") {
        let Some((shape, frames, warmup)) = parse_pictures(args.skip(1)) else {
            fail(USAGE)
        };
        gpui_platform::headless().run(move |cx| run_pictures(shape, frames, warmup, cx));
        return;
    }
    if args.peek().map(String::as_str) == Some("seek") {
        let Some((variant, depth, frames, warmup)) = parse_seek(args.skip(1)) else {
            fail(USAGE)
        };
        if variant != "glide" {
            eprintln!("gpui-bench: the {variant} variant of the seek scene is not implemented");
            exit(3)
        }
        gpui_platform::headless().run(move |cx| run_seek(depth, frames, warmup, cx));
        return;
    }
    if args.peek().map(String::as_str) == Some("paragraph") {
        let Some((name, variant, frames, warmup)) = parse_paragraph(args.skip(1)) else {
            fail(USAGE)
        };
        gpui_platform::headless().run(move |cx| run_paragraph(name, variant, frames, warmup, cx));
        return;
    }
    let Some(args) = Args::parse(args) else {
        fail(USAGE)
    };
    gpui_platform::headless().run(move |cx| run(args, cx));
}
