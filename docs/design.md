# Design

## Problem

zui is to be a Zig counterpart of [gpui](https://github.com/zed-industries/zed/tree/main/crates/gpui), the user interface library of the Zed editor. It is to be a GPU user interface library that an app can use in a retained style and in an immediate style, that is idiomatic Zig, and that builds a frame as fast as gpui or faster. Zig has no closures, no traits and no borrow checker, so gpui's shape does not carry over as it is. The project's conventions add constraints the design must honor: explicit context and allocators as in std, no hand-built runtime interface without the maintainer's approval, raw pointer casts only in an FFI directory, and no dependency without the maintainer's approval.

[dvui](https://github.com/david-vanderson/dvui) is an immediate-mode user interface library in Zig. This document says what zui takes from each, the shape that follows, and why.

## What zui takes from gpui and from dvui

| | Takes | Leaves |
|---|---|---|
| gpui | State that outlives the frame and a `render` that declares the frame from it. | Re-rendering every uncached view on every dirty frame. A view cache keyed on absolute bounds, which misses on scroll and is turned off by a click. |
| gpui | A scene of small GPU records drawn as instanced quads with signed-distance shaders. The shader math for rounded rectangles, borders, shadows and text contrast. | A universal `div` that writes over 1 KiB and boxes a style every frame, three style resolutions per element, boxed listeners, a dispatch node per element. |
| gpui | Layout results and shaped text kept between frames. Text measured in layout. Wrapping that reuses shaped glyphs. | Two locked hash lookups per glyph per frame. Draw order found with a bounds tree and sorts. Every record uploaded again every frame. |
| gpui | Hit regions from the last painted frame. Actions and a keymap with contexts. Frames drawn only on demand. A headless context for tests and benchmarks. | Entities behind counted handles, closures as listeners, and `notify` as the only way to say that something changed. |
| dvui | Declaration as plain calls with struct-literal options, scopes closed by `defer`, interaction reported by the return value, components as functions. | A global current window and a global `io`. Mutable global defaults. |
| dvui | The backend chosen at compile time with no runtime interface. Identity from hashed keys with an explicit key in loops. A test harness that drives the real frame function. | Layout that lags one frame. Shapes cut into triangles on the CPU. One draw call per shape. No text shaping. A 1 KB all-optional options struct. Swallowed allocation failures. |

## Usage (caller's view)

A view is a struct. Its fields are state that zui keeps. `Props` is what its parent hands it. `render` declares elements and handles their input in the same code.

```zig
const Counter = struct {
    count: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Counter, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .gap = 12 });
        defer ui.close(root);
        ui.print("Clicked {d} times", .{self.count}, .{ .size = 18 });
        if (button(ui, "Increment", .{ .id = .named("increment") })) self.count += 1;
    }
};

const Native = @import("native");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.counter" });
    defer app.deinit();
    _ = try app.openWindow(Counter, .{}, .{ .title = "Counter" });
    try app.run();
}
```

`Native` is the native backend, which a program imports as the module `native`. `examples/counter.zig` is this program made to run.

A component is a function over `*Ui`. Hover and pressed looks are data, so they cost no app code.

```zig
pub fn button(ui: *zui.Ui, label: []const u8, options: ButtonOptions) bool {
    const node = ui.open(.{ .id = options.id, .padding = .symmetric(12, 6), .radius = .all(6), .background = look.fill, .hover = .{ .background = look.hover }, .active = .{ .background = look.pressed }, .clickable = true, .focusable = true });
    defer ui.close(node);
    ui.write(label, .{});
    return ui.wasClicked(node);
}
```

A parent mounts child views. A row runs again only when its own props change.

```zig
for (todos.items.items) |todo| {
    _ = ui.mount(TodoRow, .{ .todos = todos, .todo = todo }, .{ .id = .index(todo.id), .width = .fill });
}
```

A test drives the real pipeline with no window.

```zig
var harness: zui.testing.Harness = .init(gpa, std.testing.io, .{});
defer harness.deinit();
const w = try harness.openWindow(TodoApp, .{ .todos = &todos, .gpa = gpa }, .{});
try w.click(.{ .id = .named("delete"), .in = .index(milk) });
try w.expectNoText("Buy milk");
try std.testing.expectEqual(0, w.lastFrame().allocated_bytes);
```

The design was written against ten call sites, from a counter to a 100,000-row table. `examples/todo.zig` runs the second of them, and its test is the tenth.

## Shape

**One rule decides what runs.** A view's body runs when its parent's body runs and the hash of its props differs from last time, or when an input event, a wake from another thread, or a timer targets the view or one of its descendants. Every run starts at the root view and walks down through `mount`, so a body always receives props computed in this frame. zui keeps a view's state and the hash of its props. It never keeps a pointer the app handed it, except the root view's props, which the app keeps alive as long as the window.

The immediate style is the same model with one view: mount nothing, and call `window.invalidate()` when state changes. The retained style splits the tree into views. The benefit grows with the split, and no second API exists.

**One body, two modes.** An event runs the bodies on the path from the root to its target in event mode. Declarations go to a scratch tape, child views off the path do not run, and queries such as `wasClicked` report the event so app code reacts in place. Then the same path runs in render mode, so the change shows everywhere it is read, in the same frame.

**Data.** Each mounted view owns a tape: its elements in declaration order as struct-of-arrays columns, where each element stores the index one past its last descendant. Layout is four linear passes over the layout columns, in the order Clay uses, so text has its width before anything needs its height. A child view is a leaf sized by its own last layout, and it lays out again only when the width it is given changes. Paint walks the tape and writes records into a scene segment the view owns, in the view's own coordinates.

**The scene is retained.** A segment changes only when its view repaints or one of its elements is patched. Hover, pressed and focus looks, caret blink, and paint transitions rewrite the few records of one element. Scrolling and moving rewrite one placement. A frame composes the visible segments into placements, which costs time in proportion to the segments on screen and not to the records in them. Records are one 48-byte extern struct for rectangles, shadows and glyphs, drawn in paint order, so nothing is sorted.

**Text.** A text stack sits behind a seam: font matching, shaping, and rasterizing one glyph. The core keeps a line cache in front of it and, for each cached line, the glyph records relative to the line's origin. Painting warm text copies records and adds an offset. No glyph is looked up. The core also finds where a line may break, by Unicode's line breaking algorithm, so that wrapping is the same on every platform and a stack has less to provide.

**Seams.** `zui.App(Backend)` is generic over a struct with `Platform`, `Renderer` and `Text`, checked at compile time. `Ui` and app code never name a backend type. `zui.testing.Backend` runs the real pipeline over a fake platform, a renderer that keeps the scene, and a text stack with fixed advances.

**Two modules.** The `zui` module is the core, in pure Zig, and links nothing. The native backend, which is Wayland, Vulkan and the text libraries on Linux, is a second module, `native`, that imports the core. A test or a custom backend uses the core alone and needs no system library.

**Errors.** Declarations return no error. The first allocation failure is kept in the `Ui`, later declarations do nothing, and the frame fails with `error.OutOfMemory`. `defer ui.close(node)` cannot `try`, and a warm render reuses capacity, so only a growing render can fail.

**Erasure.** Rendering is typed end to end, because it always happens at a `mount` call that names the view type. Only destroying a view that its parent stopped mounting needs erased calls: two function pointers per view type, one that retires the view and one that frees it. Each recovers the typed instance with `@fieldParentPtr` as std's `Io.Writer` implementations do. No `anyopaque` and no pointer cast.

### What one frame costs

| Stage | Cost | In proportion to |
|---|---|---|
| Idle | None. `App.run` blocks in the platform. | Nothing |
| Event pass | Declarations into a scratch tape | Elements of the views on the path from the root to the target |
| Render | One tape rebuild per view that runs. A props hash per mounted child. | Elements of the views whose props changed |
| Layout | Four linear passes. No shaping for text that has a cached line. | Elements of the views that rendered or were resized |
| Paint | One record per painted element. A copy and an add per glyph. | Elements of the views that were laid out |
| Patch | A rewrite of one element's records | Elements whose look changed |
| Compose | One placement per visible segment | Visible segments |
| Upload | Records of changed segments | Changed records |

A prototype measured build, layout and paint of 10,101 styled boxes at about 29 ns per box with this tape, in one run. That is a ballpark, not a result. The benchmark in `bench/` is where the claim against gpui is tested.

## Synthesis decision

Three designs were started independently from the same brief. A usage limit stopped two of them early.

- **Base.** Candidate 1 finished its usage file and thirteen module sketches. It is the base, and its probes compile on the installed compiler.
- **Agreement.** Candidate 2 had only written its probe when it stopped, and that probe builds the same core: a view recovered through `@fieldParentPtr`, one body in two modes, identity as a hash of parent and key. A prototype made before either candidate had measured the same flat tape. Three derivations reached one shape.
- **The other shape.** Candidate 3 was assigned gpui's model. Its probes show that the model can be written in Zig: a `render` that returns a nested comptime-typed tree, and listeners as 64 bytes of plain data with bound arguments. It needs a second mechanism for children known only at run time, a named method and a `notify` for every handler, and one erased pointer. It lost on fit with Zig, not on speed.

Changes made to the base:

1. **Props are not kept.** The base stored each view's props and could run a view alone from them. A view that runs alone would read whatever the app had freed since. Every run now starts at the root, and zui keeps only the hash.
2. **One record kind in paint order.** The base kept four record kinds and ordered them with two bounds trees, as gpui does. zui starts with one record and no ordering work. The scene module hides the choice, so a measurement can reverse it.
3. **A check for stale views in debug builds.** A view that reads through a pointer needs a revision beside it in its props. A debug build can run views it would have skipped and report any whose output differs.
4. **`window.invalidate()`.** It marks the root to run. Unchanged props stop the walk at every child, so it is the cheap way to say that app state changed.
5. **The native backend is a module of its own.** The base put a `Native` backend inside the core, which would make every user of the core link Wayland and Vulkan.
6. **Break opportunities come from the core.** The base asked each text stack for them.

No independent judge scored the candidates. The decision rests on their agreement and on a read of each against the rubric that came with the brief.

## Tradeoffs accepted

- We accept that app code in `render` runs twice for an event, once in each mode, in exchange for handlers written inline with no closures and no listener storage. A body must change state only inside an input query.
- We accept that a view which reads app data through a pointer must receive a revision in its props, in exchange for views that are skipped without observers or counted handles. The debug check exists to catch a forgotten one.
- We accept a 48-byte record for a glyph that needs 24, in exchange for a scene with no sorting and one draw per segment.
- We accepted a layout engine of rows and columns that left out CSS grid and flex wrap, in exchange for linear passes over flat columns. zui reversed that on 2026-12-01, as "CSS" below says.
- We accept that `zui.App(Backend)` makes the window and text types generic, in exchange for direct calls into the backend and two backends in one test binary.

## CSS

On 2026-12-01 zui took on CSS. It supports all of CSS that applies to a user interface with no HTML, not a subset, so that zui can build interfaces as rich as a web page's at a native program's speed. The goal is to be faster than an Electron or a Tauri app doing the same work, and the benchmark measures it against both.

What that means for the shape:

- **Styles come three ways, and meet in one place.** Fields an element sets in Zig, classes merged at compile time, and stylesheets in CSS syntax. All three resolve to the computed style of an element.
- **Selectors match zui's element tree.** An element has a kind, an id, classes, states and its place among its siblings, which is what CSS's selectors read. The cascade, specificity, `!important`, inheritance, custom properties and `calc()` follow the specifications.
- **Layout covers CSS's formatting models:** block and inline flow, flexbox with wrapping, grid, positioning, floats whose lines wrap around `shape-outside`, `shape-margin` and `shape-image-threshold`, and the rest the specifications define. Each mode lays out in as few passes as it can. The rows and columns of the first layout engine became the part of flexbox that a box with no flexbox field uses, as `src/layout.zig` says.
- **Paint covers CSS's visual properties:** backgrounds with images and gradients, every border style, shadows, transforms, opacity, filters and clipping, in stacking contexts that keep paint order without sorting where they can.

How it stays fast, and what each point rests on:

- **Work follows what changed, now for styles too.** A change of class, state or structure restyles only the elements whose selectors it can affect, as a browser's invalidation sets do, and an unchanged view keeps its styles, tape, layout and records.
- **A stylesheet known at compile time is compiled.** Its rules are indexed by class, id and kind in the binary, and a rule that matches by class alone costs a lookup.
- **No document, no script engine, no second process.** The app is native code that declares its elements, and the scene is retained on the GPU. zui links no browser engine and no JavaScript runtime. WebKitGTK appears in two places, and both serve only the development of zui. The reference tests (`zig build reftest`) render the same HTML and CSS with it as the answer key for what correct CSS looks like, and the web benchmark runs it as the engine Tauri uses. A project that depends on zui never builds or loads it, which `lint/checks/package.sh` shows by building such a project from the package alone.

`docs/roadmap.md` holds the order in which the style engine and the layout modes are built.

## Alternatives considered

- **gpui's model in Zig.** Entities, a `render` that returns a tree, typed listeners. It hides the frame from the author and needs closures that Zig does not have. Its public surface is larger: handles, contexts, listeners, subscriptions.
- **Immediate mode alone, as dvui has it.** Its surface is the smallest. It cannot skip work for what did not change, and the benchmark's `one-cell` variant exists to show that cost.
- **Automatic change tracking.** Recording which state a view reads, as gpui does for entities, needs every read to go through a handle. Explicit props keep app state as plain Zig values.

## Open questions and risks

- Is a revision beside each pointer prop a burden authors will accept, or do they need a helper that hashes what the pointer reaches?
- The `Box` an element is declared with holds every layout, paint and interaction field. Does building it cost enough per element to show in the `rebuild` benchmark? If so, which fields move behind a pointer?
- Which text stack, and which line breaker? Both are settled now. The native backend's text stack is Fontconfig, FreeType and HarfBuzz, through headers that `build/text.zig` translates. The core finds line breaks itself, by Unicode's line breaking algorithm, in `src/text/line_break.zig`.
- Vector paths beyond icons, images larger than an atlas page, gradients of more than two stops, accessibility, drag and drop between programs, and a second platform are not designed here. Nothing in the shape rules them out. Shadows, two-stop gradients and opacity are records of the scene, and icons draw as glyphs from TinyVG. Of those six, all but a second platform have been built since: vector paths in `src/path.zig`, tiled images in `src/image/Store.zig`, gradients of any number of stops in `src/style/paint.zig`, accessibility in `src/accessibility.zig`, and drag and drop in `src/backend/wayland/Drags.zig`.
- The installed Zig moved from `0.18.0-dev.1300` to `dev.1375` while this was written. The sketches compile on the newer one. Later moves will break things.

## Deviations in the core as built

- **The root's body is one more erased call.** A frame starts at the root, and `frame()` takes no type, so a window keeps one function pointer that runs its root view. It recovers the typed root with `@fieldParentPtr`, as destroying a view does. Every other body still runs typed, at its `mount`.
- **The core does not count allocations.** Counting needs an allocator that wraps the app's, which is a runtime interface with `anyopaque`. The testing harness counts instead. It hands its windows the allocator of a `std.testing.FailingAllocator` that never fails, and `lastFrame()` gives what one action took: `allocations` counts the new ones, and `allocated_bytes` the bytes, those of a list that grew where it lies included, as the test under "Usage" reads them. The core's `FrameStats` has no `allocations`.
- **A view is laid out in the content box of its slot.** The slot's padding and background belong to the parent. A view whose first element grows takes the slot's final height in a second layout, because a slot's height is known only after its parent's layout ends. A view whose first element fits its content takes no more width than the slot has, down to its least width, as the same boxes would in the parent. A row without room for the content asks the view for that least width, which lays the view out with no room, once until the view changes. A slot that fills has no least width, and a grid's track and a table's column take the view's content for it.
- **The slot is the last containing block of its view.** An `absolute` element with nothing positioned around it in its view goes by the slot, and a clip around the slot cuts it. A browser would look past the view, to the nearest positioned element of the page, and leave out the clips inside of that one. zui differs because a view is laid out by the size of its slot alone, so that a change around the slot lays it out again only where that size changes.
- **A view goes to the level of the stacking context that its first element makes.** The slot stands for that context among the elements of the view around it, so a card that fades, turns or has a `z-index` paints and takes the pointer as it would had the parent declared it. One whose first element is positioned with no `z-index` goes in tree order among those at level 0, where another view in the same parent has a level, and among the elements in flow elsewhere. A view in which nothing asks for the order of CSS 2.2 Appendix E paints as its tree stands, in one pass, and hands nothing to the view around it. So an element further inside a view is ordered among those of the view around it only where its own view positions or floats an element. A browser orders every stacking context of the page so.
- **`Ui.open` is inline.** A `Box` handed over in memory made `open` wait on the stores of its caller. Inline, the large `rebuild` frame took about 298 µs where it had taken about 390 µs, as the medians of three interleaved runs on a loaded machine.
- **The linter does not judge the name of a struct with no fields.** `declaration_naming` took a stateless view and `Props = struct {}` for namespaces and asked for snake_case. That check is off, so a view with no state keeps its TitleCase name with no comment. `lint/README.md` has the count that decided it.

## First implementation step

Build the core without a window: the tape, `Ui`, views and `mount`, layout, paint into the scene, and the testing backend, then the grid scenes of `bench/scenes.md` against the gpui baseline.

This step was done on 2026-11-30. `bench/results/2026-11-30.md` records the first run of the benchmark's scenes in zui and in gpui. `docs/roadmap.md` holds the steps since.
