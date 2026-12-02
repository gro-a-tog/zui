//! The notes app of the benchmark in gpui, written as gpui's own examples
//! and Zed write a view: one entity that renders the whole window from its
//! state on each notify, a `uniform_list` for the notes in the sidebar,
//! styles in Rust with the values of `examples/notes.css`, which zui, Electron
//! and Tauri read, and `deferred` for the menu so that it paints over the
//! note. gpui has no text field outside Zed's editor, so the search field is
//! the least one: a focusable box that takes printable keys and Backspace,
//! with no caret, selection or input method, which costs less than the
//! fields of the other sides.
//!
//! `gpui-bench notes <mode>` opens it on gpui's Wayland platform at the size
//! of the isolated compositor's output, and does what `examples/notes.zig`
//! does with `--bench <mode>`: `startup` prints what the window shows once
//! its first frame is up, `edits` adds a hundred characters to the shown
//! note, one a frame, then prints that, and `search`, `select` and `edit`
//! with a count of frames and of warm-up frames time each change from the
//! change of state to the end of the present of the frame that shows it, as
//! `fit.rs` reads it, and print their statistics. The notes and the changes
//! are those of every side, `Notes.make`, `Notes.search`, `Notes.select`
//! and `Notes.edit` in `examples/notes.zig`.

use std::cell::RefCell;
use std::process::exit;
use std::rc::Rc;
use std::sync::Arc;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use gpui::{
    App, Application, Bounds, BoxShadow, Context, Div, Entity, FocusHandle, FontWeight, Hsla,
    Image, ImageFormat, KeyDownEvent, MouseButton, ObjectFit, Pixels, SharedString, Size, Stateful,
    TitlebarOptions, Window, WindowBounds, WindowOptions, deferred, div, img, point, prelude::*,
    px, rgb, rgba, size, uniform_list,
};

use crate::fail;
use crate::fit::{self, FitPlatform};
use crate::grid::FONT_FAMILY;

const WORDS: [&str; 48] = [
    "harbor", "lantern", "quiet", "river", "stone", "maple", "orbit", "copper", "meadow", "signal",
    "winter", "garden", "pocket", "thread", "candle", "valley", "summit", "ember", "willow",
    "compass", "marble", "anchor", "cedar", "drift", "falcon", "glacier", "hollow", "island",
    "juniper", "kettle", "ledger", "mosaic", "north", "oak", "pepper", "quarry", "raven", "saddle",
    "timber", "umber", "velvet", "wander", "yarrow", "zephyr", "basil", "cobalt", "dune", "fable",
];
const COUNT: usize = 200;
const SEARCHED: &str = "stone candle";
const TYPED: &str = "and then ";
const EDITS: usize = 100;
/// The height of a row and the margin under it, as the sheet makes it on
/// the web, where the rows stand 51 apart.
const ROW_HEIGHT: f32 = 51.;
const PICTURE: &[u8] = include_bytes!("../../../examples/images.png");

/// The colors of `examples/notes.css`.
mod color {
    pub const PAGE: u32 = 0xffffff;
    pub const INK: u32 = 0x1f2328;
    pub const MUTED: u32 = 0x59636e;
    pub const PLACEHOLDER: u32 = 0x6e7781;
    pub const SIDEBAR: u32 = 0xf6f8fa;
    pub const EDGE: u32 = 0xd0d7de;
    pub const FOCUS: u32 = 0x0969da;
    pub const ROW_HOVER: u32 = 0xeaeef2;
    pub const ROW_ACTIVE: u32 = 0xd8dee4;
    pub const SELECTED: u32 = 0xddf4ff;
    pub const TOOL: u32 = 0xf6f8fa;
    pub const TOOL_HOVER_EDGE: u32 = 0xafb8c1;
    pub const TOOL_ACTIVE: u32 = 0xd0d7de;
    pub const TOOL_ACTIVE_EDGE: u32 = 0x8c959f;
    pub const PRIMARY: u32 = 0x1f883d;
    pub const PRIMARY_EDGE: u32 = 0x1a7f37;
    pub const PRIMARY_HOVER_EDGE: u32 = 0x116329;
    pub const PRIMARY_ACTIVE_EDGE: u32 = 0x0d4d21;
    pub const ITEM_ACTIVE: u32 = 0xb6e3ff;
}

struct Note {
    title: SharedString,
    paragraphs: [SharedString; 3],
    has_picture: bool,
    /// The title and the paragraphs in lower case, which a search reads.
    lower: String,
}

impl Note {
    fn index(&mut self) {
        self.lower = format!(
            "{}\n{}\n{}\n{}",
            self.title, self.paragraphs[0], self.paragraphs[1], self.paragraphs[2]
        )
        .to_lowercase();
    }
}

/// The generator of every side: a linear congruential generator of 32 bits.
struct Lcg(u32);

impl Lcg {
    fn below(&mut self, n: u32) -> u32 {
        self.0 = self.0.wrapping_mul(1664525).wrapping_add(1013904223);
        (self.0 >> 16) % n
    }

    fn phrase(&mut self, n: u32) -> String {
        let mut out = String::new();
        for i in 0..n {
            let word = WORDS[self.below(WORDS.len() as u32) as usize];
            if i == 0 {
                out.push(word.as_bytes()[0].to_ascii_uppercase() as char);
                out.push_str(&word[1..]);
            } else {
                out.push(' ');
                out.push_str(word);
            }
        }
        out
    }
}

/// The notes, the text of the search field, which note shows, and the
/// notes that hold the query.
struct Notes {
    items: Vec<Note>,
    query: String,
    selected: usize,
    matching: Vec<usize>,
}

impl Notes {
    fn make() -> Self {
        let mut lcg = Lcg(0x2545_f491);
        let items = (0..COUNT)
            .map(|i| {
                let n = 2 + lcg.below(4);
                let title = lcg.phrase(n).into();
                let paragraphs = std::array::from_fn(|_| {
                    let n = 18 + lcg.below(30);
                    (lcg.phrase(n) + ".").into()
                });
                let mut note = Note {
                    title,
                    paragraphs,
                    has_picture: i % 10 == 0,
                    lower: String::new(),
                };
                note.index();
                note
            })
            .collect();
        let mut notes = Self {
            items,
            query: String::new(),
            selected: 0,
            matching: Vec::with_capacity(COUNT),
        };
        notes.filter();
        notes
    }

    fn filter(&mut self) {
        let query = self.query.to_lowercase();
        self.matching.clear();
        self.matching.extend(
            self.items
                .iter()
                .enumerate()
                .filter(|(_, note)| note.lower.contains(&query))
                .map(|(i, _)| i),
        );
    }

    /// Keystroke `frame`: types `SEARCHED` a letter at a time and erases it.
    fn search(&mut self, frame: usize) {
        let step = frame % (2 * SEARCHED.len());
        if step < SEARCHED.len() {
            self.query.push_str(&SEARCHED[step..step + 1]);
        } else {
            self.query.pop();
        }
        self.filter();
    }

    fn select(&mut self, frame: usize) {
        self.selected = (frame * 37 + 1) % COUNT;
    }

    /// Edit `frame`: one more character before the full stop of the first
    /// paragraph of the shown note.
    fn edit(&mut self, frame: usize) {
        let note = &mut self.items[self.selected];
        let first = &note.paragraphs[0];
        let at = first.len() - 1;
        let character = &TYPED[frame % TYPED.len()..frame % TYPED.len() + 1];
        note.paragraphs[0] = format!("{}{}{}", &first[..at], character, &first[at..]).into();
        note.index();
        self.filter();
    }
}

/// What the view declared the last time it rendered, which the benchmark
/// checks against the state.
#[derive(Default, Clone, Copy)]
struct Shown {
    rows: usize,
    note: usize,
    paragraph_bytes: usize,
}

pub struct NotesView {
    notes: Notes,
    shown: Shown,
    focus: FocusHandle,
    menu_open: bool,
    picture: Arc<Image>,
}

impl NotesView {
    fn new(cx: &mut Context<Self>) -> Self {
        Self {
            notes: Notes::make(),
            shown: Shown::default(),
            focus: cx.focus_handle(),
            menu_open: false,
            picture: Arc::new(Image::from_bytes(ImageFormat::Png, PICTURE.to_vec())),
        }
    }

    fn key_down(&mut self, event: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        let keystroke = &event.keystroke;
        if keystroke.key == "backspace" {
            self.notes.query.pop();
        } else if let Some(text) = keystroke
            .key_char
            .as_ref()
            .filter(|_| !keystroke.modifiers.control && !keystroke.modifiers.alt)
        {
            self.notes.query.push_str(text);
        } else {
            return;
        }
        self.notes.filter();
        cx.notify();
    }

    fn search_field(&self, window: &Window, cx: &mut Context<Self>) -> Stateful<Div> {
        let focused = self.focus.is_focused(window);
        let query = &self.notes.query;
        div()
            .id("search")
            .track_focus(&self.focus)
            .on_key_down(cx.listener(Self::key_down))
            .on_mouse_down(
                MouseButton::Left,
                cx.listener(|this, _, window, cx| window.focus(&this.focus, cx)),
            )
            .px(px(10.))
            .py(px(7.))
            .border_1()
            .border_color(rgb(if focused { color::FOCUS } else { color::EDGE }))
            .rounded(px(6.))
            .bg(rgb(color::PAGE))
            .line_height(px(16.))
            .child(if query.is_empty() {
                div()
                    .text_color(rgb(color::PLACEHOLDER))
                    .child("Search notes")
            } else {
                div().child(SharedString::from(query.clone()))
            })
    }

    fn row(&self, i: usize, cx: &mut Context<Self>) -> Div {
        let note = &self.notes.items[i];
        div().h(px(ROW_HEIGHT)).pb(px(2.)).child(
            div()
                .id(i)
                .size_full()
                .flex()
                .flex_col()
                .gap(px(3.))
                .px(px(10.))
                .py(px(8.))
                .rounded(px(6.))
                .cursor_pointer()
                .when(i == self.notes.selected, |row| row.bg(rgb(color::SELECTED)))
                .when(i != self.notes.selected, |row| {
                    row.hover(|style| style.bg(rgb(color::ROW_HOVER)))
                })
                .active(|style| style.bg(rgb(color::ROW_ACTIVE)))
                .on_click(cx.listener(move |this, _, _, cx| {
                    this.notes.selected = i;
                    cx.notify();
                }))
                .child(
                    div()
                        .font_weight(FontWeight::BOLD)
                        .line_height(px(16.))
                        .truncate()
                        .child(note.title.clone()),
                )
                .child(
                    div()
                        .text_color(rgb(color::MUTED))
                        .text_size(px(12.))
                        .line_height(px(14.))
                        .truncate()
                        .child(note.paragraphs[0].clone()),
                ),
        )
    }

    fn sidebar(&mut self, window: &Window, cx: &mut Context<Self>) -> impl IntoElement {
        let rows = self.notes.matching.len();
        div()
            .w(px(300.))
            .flex_none()
            .flex()
            .flex_col()
            .min_h(px(0.))
            .bg(rgb(color::SIDEBAR))
            .border_r_1()
            .border_color(rgb(color::EDGE))
            .child(
                div()
                    .flex()
                    .flex_col()
                    .gap(px(10.))
                    .pt(px(14.))
                    .px(px(12.))
                    .pb(px(10.))
                    .child(
                        div()
                            .text_size(px(18.))
                            .line_height(px(21.))
                            .font_weight(FontWeight::BOLD)
                            .child("Notes"),
                    )
                    .child(self.search_field(window, cx)),
            )
            .child(
                uniform_list(
                    "rows",
                    rows,
                    cx.processor(|this, range: std::ops::Range<usize>, _, cx| {
                        range
                            .map(|r| this.row(this.notes.matching[r], cx))
                            .collect::<Vec<_>>()
                    }),
                )
                .flex_1()
                .min_h(px(0.))
                .px(px(8.))
                .pb(px(8.)),
            )
            .child(
                div()
                    .px(px(12.))
                    .py(px(8.))
                    .border_t_1()
                    .border_color(rgb(color::EDGE))
                    .text_color(rgb(color::MUTED))
                    .text_size(px(12.))
                    .line_height(px(14.))
                    .child(SharedString::from(format!("{rows} of {COUNT} notes"))),
            )
    }

    fn toolbar(&self, cx: &mut Context<Self>) -> impl IntoElement {
        let menu = deferred(
            div()
                .absolute()
                .top(px(36.))
                .right(px(0.))
                .w(px(200.))
                .p(px(4.))
                .flex()
                .flex_col()
                .bg(rgb(color::PAGE))
                .border_1()
                .border_color(rgb(color::EDGE))
                .rounded(px(8.))
                .shadow(vec![BoxShadow {
                    color: Hsla::from(rgba(0x8c959f66)),
                    offset: point(px(0.), px(8.)),
                    blur_radius: px(24.),
                    spread_radius: px(0.),
                    inset: false,
                }])
                .on_mouse_down_out(cx.listener(|this, _, _, cx| {
                    this.menu_open = false;
                    cx.notify();
                }))
                .children(
                    ["Duplicate", "Export as text", "Move to trash"]
                        .into_iter()
                        .enumerate()
                        .map(|(i, label)| {
                            div()
                                .id(("item", i))
                                .px(px(10.))
                                .py(px(6.))
                                .rounded(px(4.))
                                .line_height(px(16.))
                                .cursor_pointer()
                                .hover(|style| style.bg(rgb(color::SELECTED)))
                                .active(|style| style.bg(rgb(color::ITEM_ACTIVE)))
                                .on_click(cx.listener(|this, _, _, cx| {
                                    this.menu_open = false;
                                    cx.notify();
                                }))
                                .child(label)
                        }),
                ),
        );
        div()
            .flex()
            .flex_row()
            .items_center()
            .gap(px(8.))
            .px(px(16.))
            .py(px(10.))
            .border_b_1()
            .border_color(rgb(color::EDGE))
            .child(tool("new", "New note", true))
            .child(tool("pin", "Pin", false))
            .child(tool("share", "Share", false))
            .child(div().flex_1())
            .child(
                div()
                    .relative()
                    .child(
                        tool("more", "•••", false).on_click(cx.listener(|this, _, _, cx| {
                            this.menu_open = !this.menu_open;
                            cx.notify();
                        })),
                    )
                    .when(self.menu_open, |anchor| anchor.child(menu)),
            )
    }

    fn editor(&self) -> impl IntoElement {
        let note = &self.notes.items[self.notes.selected];
        div()
            .id("pane")
            .flex_1()
            .min_h(px(0.))
            .overflow_y_scroll()
            .flex()
            .flex_col()
            .gap(px(14.))
            .px(px(40.))
            .py(px(24.))
            .child(
                div()
                    .text_size(px(26.))
                    .line_height(px(30.))
                    .font_weight(FontWeight::BOLD)
                    .child(note.title.clone()),
            )
            .child(
                div()
                    .text_color(rgb(color::MUTED))
                    .text_size(px(12.))
                    .line_height(px(14.))
                    .child(SharedString::from(format!(
                        "Note {} of {COUNT}, 3 paragraphs",
                        self.notes.selected + 1
                    ))),
            )
            .when(note.has_picture, |pane| {
                pane.child(
                    img(self.picture.clone())
                        .w(px(320.))
                        .h(px(200.))
                        .flex_none()
                        .rounded(px(8.))
                        .object_fit(ObjectFit::Cover),
                )
            })
            .children(note.paragraphs.iter().map(|paragraph| {
                div()
                    .text_size(px(15.))
                    .line_height(px(24.))
                    .child(paragraph.clone())
            }))
    }
}

/// A button of the toolbar that reads `label`.
fn tool(id: &'static str, label: &'static str, primary: bool) -> Stateful<Div> {
    let (bg, edge, hover_bg, hover_edge, active_bg, active_edge) = if primary {
        (
            color::PRIMARY,
            color::PRIMARY_EDGE,
            color::PRIMARY_EDGE,
            color::PRIMARY_HOVER_EDGE,
            color::PRIMARY_HOVER_EDGE,
            color::PRIMARY_ACTIVE_EDGE,
        )
    } else {
        (
            color::TOOL,
            color::EDGE,
            color::ROW_HOVER,
            color::TOOL_HOVER_EDGE,
            color::TOOL_ACTIVE,
            color::TOOL_ACTIVE_EDGE,
        )
    };
    div()
        .id(id)
        .flex()
        .flex_row()
        .items_center()
        .px(px(12.))
        .py(px(6.))
        .border_1()
        .border_color(rgb(edge))
        .rounded(px(6.))
        .bg(rgb(bg))
        .line_height(px(16.))
        .cursor_pointer()
        .when(primary, |button| button.text_color(rgb(color::PAGE)))
        .hover(move |style| style.bg(rgb(hover_bg)).border_color(rgb(hover_edge)))
        .active(move |style| style.bg(rgb(active_bg)).border_color(rgb(active_edge)))
        .child(label)
}

impl Render for NotesView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let note = &self.notes.items[self.notes.selected];
        self.shown = Shown {
            rows: self.notes.matching.len(),
            note: self.notes.selected,
            paragraph_bytes: note.paragraphs[0].len(),
        };
        div()
            .size_full()
            .flex()
            .flex_row()
            .bg(rgb(color::PAGE))
            .text_color(rgb(color::INK))
            .font_family(FONT_FAMILY)
            .text_size(px(14.))
            .child(self.sidebar(window, cx))
            .child(
                div()
                    .flex_1()
                    .min_w(px(0.))
                    .flex()
                    .flex_col()
                    .child(self.toolbar(cx))
                    .child(self.editor()),
            )
    }
}

/// What `gpui-bench notes` runs.
#[derive(Clone, Copy)]
pub enum Mode {
    Startup,
    Edits,
    Frames {
        action: Action,
        frames: usize,
        warmup: usize,
    },
}

#[derive(Clone, Copy)]
pub enum Action {
    Search,
    Select,
    Edit,
}

impl Action {
    fn name(self) -> &'static str {
        match self {
            Self::Search => "search",
            Self::Select => "select",
            Self::Edit => "edit",
        }
    }

    fn apply(self, notes: &mut Notes, frame: usize) {
        match self {
            Self::Search => notes.search(frame),
            Self::Select => notes.select(frame),
            Self::Edit => notes.edit(frame),
        }
    }
}

impl Mode {
    /// Reads `<startup|edits>` or `<search|select|edit> <frames> <warmup>`.
    pub fn parse(mut args: impl Iterator<Item = String>) -> Option<Self> {
        let mode = match args.next()?.as_str() {
            "startup" => Self::Startup,
            "edits" => Self::Edits,
            name => {
                let action = match name {
                    "search" => Action::Search,
                    "select" => Action::Select,
                    "edit" => Action::Edit,
                    _ => return None,
                };
                let frames = args.next()?.parse().ok().filter(|&frames| frames > 0)?;
                let warmup = args.next()?.parse().ok()?;
                Self::Frames {
                    action,
                    frames,
                    warmup,
                }
            }
        };
        args.next().is_none().then_some(mode)
    }
}

/// The size of the isolated compositor's output, which every side fills.
fn window_size() -> Size<Pixels> {
    size(px(1280.), px(720.))
}

/// Opens the app on gpui's Wayland platform and runs `mode` until it ends
/// the process or the process is stopped.
pub fn run(mode: Mode) {
    let platform = FitPlatform::new(gpui_platform::current_platform(false), window_size());
    Application::with_platform(Rc::new(platform)).run(move |cx| open(cx, mode));
}

fn open(cx: &mut App, mode: Mode) {
    if cx.compositor_name() != "Wayland" {
        fail(format!(
            "expected the Wayland platform, got {:?}",
            cx.compositor_name()
        ));
    }
    let options = WindowOptions {
        window_bounds: Some(WindowBounds::Windowed(Bounds::new(
            point(px(0.), px(0.)),
            window_size(),
        ))),
        titlebar: Some(TitlebarOptions {
            title: Some("Notes".into()),
            ..Default::default()
        }),
        app_id: Some("dev.zui.notes".into()),
        ..Default::default()
    };
    cx.open_window(options, move |window, cx| {
        let view = cx.new(NotesView::new);
        let driven = view.clone();
        // gpui draws once inside `open_window`, before the compositor gives
        // the window its size, and that frame never reaches the screen. The
        // callbacks of the next frame run just before the first frame on
        // screen draws.
        window.on_next_frame(move |window, _| match mode {
            Mode::Startup => {
                let drawn_at = epoch_ms();
                window.on_next_frame(move |_, cx| {
                    print(cx, &driven, Head::startup("notes", None, drawn_at), None)
                });
            }
            Mode::Edits => window.on_next_frame(move |window, cx| {
                drive(
                    window,
                    cx,
                    Driver::new(driven, Action::Edit, EDITS, 0, true),
                );
            }),
            Mode::Frames {
                action,
                frames,
                warmup,
            } => window.on_next_frame(move |window, cx| {
                drive(
                    window,
                    cx,
                    Driver::new(driven, action, frames, warmup, false),
                );
            }),
        });
        view
    })
    .unwrap_or_else(|error| fail(format!("open_window: {error:#}")));
}

/// The changes of a run, one a frame.
struct Driver {
    view: Entity<NotesView>,
    action: Action,
    frames: usize,
    warmup: usize,
    /// Whether this is `edits`, which keeps the window open after its last
    /// change and prints the line of a start-up.
    is_edits: bool,
    frame: usize,
    started: Option<Instant>,
    last_epoch_ms: f64,
    samples: Vec<u64>,
}

impl Driver {
    fn new(
        view: Entity<NotesView>,
        action: Action,
        frames: usize,
        warmup: usize,
        is_edits: bool,
    ) -> Rc<RefCell<Self>> {
        Rc::new(RefCell::new(Self {
            view,
            action,
            frames,
            warmup,
            is_edits,
            frame: 0,
            started: None,
            last_epoch_ms: 0.,
            samples: Vec::with_capacity(frames),
        }))
    }
}

/// Runs in the callbacks of a frame, before it draws: takes the sample of
/// the change the last frame showed, from the change to the end of that
/// frame's present, then makes the next change, which this frame draws and
/// presents. A change in the callbacks of a frame marks the window, and gpui
/// draws a marked window in the same turn, so no wait for the display falls
/// inside a sample.
fn drive(window: &mut Window, cx: &mut App, driver: Rc<RefCell<Driver>>) {
    let mut d = driver.borrow_mut();
    if let Some(started) = d.started.take() {
        let presented = fit::last_present()
            .filter(|&at| at > started)
            .unwrap_or_else(|| fail("a change reached no present"));
        if d.frame > d.warmup {
            d.samples.push((presented - started).as_nanos() as u64);
        }
    }
    let total = d.warmup + d.frames;
    if d.frame == total {
        if d.is_edits {
            print(
                cx,
                &d.view,
                Head::startup("notes-edited", Some(EDITS), d.last_epoch_ms),
                None,
            );
        } else {
            let head = Head {
                scene: Some("notes"),
                action: Some(d.action.name()),
                frames: Some(d.frames),
                warmup: Some(d.warmup),
                done: true,
                ..Head::default()
            };
            let mut samples = std::mem::take(&mut d.samples);
            print(cx, &d.view, head, Some(&mut samples));
            // calloop clears its stop flag when the loop starts, so
            // `cx.quit()` here would be lost.
            exit(0);
        }
        return;
    }
    if d.frame + 1 == total {
        d.last_epoch_ms = epoch_ms();
    }
    d.started = Some(Instant::now());
    let (action, frame) = (d.action, d.frame);
    d.view.update(cx, |view, cx| {
        action.apply(&mut view.notes, frame);
        cx.notify();
    });
    d.frame += 1;
    drop(d);
    window.on_next_frame(move |window, cx| drive(window, cx, driver));
}

/// The fields of a line that differ between the modes.
#[derive(Default)]
struct Head {
    kind: Option<&'static str>,
    app: Option<&'static str>,
    scene: Option<&'static str>,
    action: Option<&'static str>,
    frames: Option<usize>,
    warmup: Option<usize>,
    edits: Option<usize>,
    first_frame_epoch_ms: Option<f64>,
    done: bool,
}

impl Head {
    fn startup(app: &'static str, edits: Option<usize>, at: f64) -> Self {
        Self {
            kind: Some("startup"),
            app: Some(app),
            edits,
            first_frame_epoch_ms: Some(at),
            ..Self::default()
        }
    }
}

/// Prints one line of JSON with the fields of the other sides: `head`, the
/// statistics of `samples`, and what the view showed beside what the state
/// says it should.
fn print(cx: &App, view: &Entity<NotesView>, head: Head, samples: Option<&mut Vec<u64>>) {
    let view = view.read(cx);
    let notes = &view.notes;
    let note = &notes.items[notes.selected];
    let shown = view.shown;
    let expected_rows = notes
        .items
        .iter()
        .filter(|item| item.lower.contains(&notes.query.to_lowercase()))
        .count();
    let mut fields: Vec<String> = Vec::new();
    let text = |value: &str| format!("\"{}\"", value.replace('\\', "\\\\").replace('"', "\\\""));
    if let Some(kind) = head.kind {
        fields.push(format!("\"kind\":{}", text(kind)));
    }
    if let Some(app) = head.app {
        fields.push(format!("\"app\":{}", text(app)));
    }
    if let Some(scene) = head.scene {
        fields.push(format!("\"scene\":{}", text(scene)));
    }
    if let Some(action) = head.action {
        fields.push(format!("\"action\":{}", text(action)));
    }
    for (name, value) in [
        ("frames", head.frames),
        ("warmup", head.warmup),
        ("edits", head.edits),
    ] {
        if let Some(value) = value {
            fields.push(format!("\"{name}\":{value}"));
        }
    }
    if let Some(at) = head.first_frame_epoch_ms {
        fields.push(format!("\"first_frame_epoch_ms\":{at:.3}"));
    }
    fields.push("\"lib\":\"gpui\"".into());
    fields.push(format!("\"notes\":{COUNT}"));
    fields.push(format!("\"query\":{}", text(&notes.query)));
    fields.push(format!("\"rows\":{}", shown.rows));
    fields.push(format!("\"shown\":{}", shown.note));
    fields.push(format!("\"title\":{}", text(&note.title)));
    fields.push(format!("\"paragraph_bytes\":{}", shown.paragraph_bytes));
    let matches = shown.rows == expected_rows
        && shown.note == notes.selected
        && shown.paragraph_bytes == note.paragraphs[0].len();
    fields.push(format!("\"output_matches\":{matches}"));
    if let Some(samples) = samples {
        samples.sort_unstable();
        let mean = samples.iter().sum::<u64>() / samples.len() as u64;
        fields.push(format!(
            "\"median_ns\":{},\"p10_ns\":{},\"p90_ns\":{},\"min_ns\":{},\"max_ns\":{},\"mean_ns\":{mean}",
            crate::percentile(samples, 50),
            crate::percentile(samples, 10),
            crate::percentile(samples, 90),
            samples[0],
            samples[samples.len() - 1],
        ));
    }
    if head.done {
        fields.push("\"done\":true".into());
    }
    println!("{{{}}}", fields.join(","));
}

fn epoch_ms() -> f64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0., |since| since.as_secs_f64() * 1000.)
}
