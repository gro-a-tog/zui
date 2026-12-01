# Roadmap

zui is built in phases. Each phase ends in a check that someone can run. A
phase is done when its check passes, not when its code exists.
`docs/design.md` has the shape these phases build.

| Phase | What it adds | Done when |
|---|---|---|
| 0. Scaffold | The package, the test step, the linters, the verification skill. | `zig build test` and `zig build lint` pass, and the lint canary fails as it should. Done. |
| 1. Core | The tape, `Ui`, views and `mount`, layout, paint into the scene, and the testing backend. No window. | The tests pass. The benchmark builds the `rebuild` and `one-cell` scenes of `bench/scenes.md` in zui and in gpui, and zui's median frame time is at or below gpui's on both, over at least five interleaved runs. Done on 2026-11-30. 224 tests pass, and zui's median is below gpui's in all eight grid configurations over five interleaved rounds, by 50 times at the least. `bench/results/2026-11-30.md` has the table and what limits it. |
| 2. Pixels | A Wayland platform and a Vulkan renderer that draws the scene: rectangles, borders, rounded corners. | An example window runs in the isolated compositor of the `verify-zui` skill, and its screenshot shows the declared rectangles. The feature map gains its first window. Done on 2026-11-30. `examples/boxes.zig` runs in the isolated compositor, and its screenshot shows the declared rectangles, borders and rounded corners in the declared colors. The record shader is compiled by the forge's glslang, so the build needs no system shader tool. Its feature files are `features/examples.md` and `features/vulkan.md`. |
| 3. Text | A text stack behind the seam, the line cache, the glyph atlas, wrapping. | A screenshot shows shaped, wrapped text. The benchmark's `text` variant runs on both sides. Text reaches a frame through `ui.write` and `ui.print`. `examples/boxes.zig` labels its bar and cards in a real window, shaped by HarfBuzz from a Fontconfig face and drawn from the Vulkan atlas. The benchmark's `text` variant runs on both sides, and zui builds it 30 to 116 times faster than gpui (`bench/results/2026-11-30.md`). `examples/paragraph.zig` shows a wrapped paragraph, labels cut with an ellipsis and a paragraph of three lines in a real window. Done on 2026-11-30. |
| 4. Input | Pointer and keyboard, focus, clicks, hover and pressed looks, the keymap. | The counter example is driven through virtual input in the isolated compositor, and the screenshot shows the new count. Done on 2026-11-30. `examples/counter.zig` runs in the isolated compositor: a click, two more, then Tab and Enter, each followed by a screenshot that reads 1, 3 and 4. Hover changes the button's color with no body run, and an idle minute wakes the loop not once. `features/examples.md` drives it. |
| 5. Scrolling | Scroll containers and the virtual list. | A 100,000-row table scrolls, and a scroll inside the overscan margin runs no app code. A scrolling scene joins the benchmark. Done on 2026-12-01. Scroll containers clip, and a wheel scroll moves one placement with no body, layout or paint. `examples/table.zig` scrolls a virtual list of 100,000 rows in a real window, and a scroll inside its overscan margin runs no body. The benchmark's `scroll` scene runs on both libraries (`bench/results/2026-11-30-scroll.md`), and its `table` scene on zui's side. |
| 6. Editing | Text fields, selection, input methods, the clipboard. | The todo example's test passes headless and its window accepts typed and composed text. Done on 2026-12-01. `zig build test-todo` passes headless. In the isolated compositor the todo window took `Buy milk`, typed and entered, as a new row, and `caf'e` typed with a compose file as `café`. The compositor offers no input method, so an input method's composition is proven by the core's tests and the Wayland platform's, which the clipboard and input method recipe runs. |
| 7. Looks | Shadows, anchored overlays, transitions, images, vector paths. | The popover and the animated panel of the design's call sites run, each with a screenshot. |
| 8. Reach | Work on other threads through `std.Io`, several windows, accessibility. | A background task updates a view, two windows run at once, and a screen reader names a button. |
| 9. Platforms | X11, macOS, Windows. | The counter example runs on each. |

## CSS, all of it, faster than a web app

The owner decided on 2026-12-01 that zui supports CSS fully, and that a zui app must be faster than the same app in Electron or Tauri. `docs/design.md`, "CSS", has what that means for the shape. These milestones run beside the phases above, each ending in a check someone can run.

| Milestone | What it adds | Done when |
|---|---|---|
| C1. Syntax | CSS Syntax Level 3 and Selectors Level 4, parsed whole, at compile time and at run time. | A corpus of real stylesheets parses with no error, and every construct the specifications define has a test. |
| C2. Cascade | Selector matching against zui's element tree, specificity, origins, `!important`, inheritance, custom properties, `calc()` and every unit. Inheritance takes over from `Ui.styleText`, whose fixed array holds 32 nested levels and fails the frame past them, and keeps no limit. | Computed styles of test trees match the specifications' own examples. |
| C3. Flexbox | Flexbox whole: wrapping, basis, grow and shrink, `order`, `align-self` and `align-content`, auto margins. Borders take layout space and `box-sizing` resolves as CSS says, where a zui border took none. | Reference tests match WebKitGTK's rendering of the same HTML and CSS. Done: six flexbox pages and the borders page match to the pixel, and `.audit/probes/layout-flex/README.md` lists what waits, such as text baselines and the paint order that `order` sets. |
| C4. Grid | Grid whole: tracks, `fr`, `minmax()`, `repeat()`, auto placement, areas, spans. | As C3. Done: sixteen grid pages match to the pixel. The second round of track sizing and baseline alignment wait, as the comment at the top of `src/layout.zig` says. |
| C5. Flow | Block and inline flow, margins that collapse, positioning, floats, and stacking contexts with `z-index`. A text keeps the fraction of its width, which `sizeOf` in `src/text/LineCache.zig` rounds up today, so the reference test `text-width` passes. | As C3. |
| C6. Paint | Every border style, backgrounds with images and gradients, shadows, transforms, filters, clipping and masks, blend modes. | As C3. |
| C7. Motion | Transitions and `@keyframes` animations that run no app code per frame. | As C3, at sampled times. |
| C8. Queries | Media queries and container queries. | As C3, at several window sizes. |
| W. Web speed | The benchmark's scenes and a styled app, in Electron and in Tauri, beside zui. A Tauri app keeps its state in Rust and sends each change through Tauri's IPC to its page, and the benchmark times that path too. | zui is substantially faster than Tauri and Electron on every measure, by the benchmark: the time from a change of state to the frame, start-up, memory and the cost of sitting idle. The bar for "substantially" is set from the first numbers. |

WebKitGTK 2.54 is on the development machine, so a reference test can render the same HTML and CSS with it and compare pictures with zui's software renderer. `zig build reftest` does it for each directory of `tests/reftest/`, and `.audit/probes/reftest/README.md` lists where zui and CSS differ.

`docs/research/css-engine.md` designs the engine: the element tree that selectors read, matching and the cascade compiled at build time, computed values, the layout modes, paint, and where zui spends less than a browser. Its section 8 orders the work as 21 lanes, each with the check that ends it.

## Decisions the owner made

On 2026-11-30 the owner decided that zui takes its libraries from the forks the owner keeps on Zig master at `https://github.com/gro-a-tog`. The first build had linked system libraries through translated headers and written the rest by hand. Each row below is a lane that moves one layer.

| Layer | First build | Now |
|---|---|---|
| Images | A PNG encoder written by hand, and a decoder under way. | `zigimg`, branch `zig-master`. It decodes every format it detects and writes PNG. |
| Wayland | `wayland-scanner` C glue, translated headers, wrappers typed by hand. | `zig-wayland`. |
| Keyboard | Translated `xkbcommon` headers, wrappers typed by hand. | `zig-xkbcommon`, if it builds with the installed compiler. Its last commit is from March 2025. |
| Unicode data | Tables for line breaking and grapheme clusters, each from a generator in `tools/`. | `uucode`, for whatever of that data it has. |
| Shaders | GLSL compiled by the system's `glslc`. | The same GLSL compiled by `glslang_zig`. The shader also exists in Zig for the SPIR-V backend and is tested against the GLSL one, with no difference in any channel. |
| Fonts | Fontconfig, FreeType and HarfBuzz from the system. | `inter` as the bundled font and `freetype` from the forge. Fontconfig and HarfBuzz stay system libraries, since the forge has neither. |

On 2026-12-01 the owner decided two more things. Styling comes in three layers: CSS's vocabulary as fields an element can set, reusable styles merged at compile time, and real `.css` files parsed at compile time into those styles, both the Zig way and the files. And the GPU and the compositor redraw only what changed: zui computes the damage of each frame, tells the compositor, and draws only that. Lanes `looks`, `style-classes`, `css-files` and `damage` build them.

The owner also decided, on 2026-12-01, that zui supports all of CSS that applies to an interface with no HTML, keeps its lead over gpui at every landing, and is substantially faster than Tauri and Electron. gpui is the comparison of a Rust toolkit with a Zig one. Tauri draws with WebKitGTK, so its frames are WebKit's, and its Rust side is the app's state and the IPC that carries each change to the page.

Style sheets are compiled at build time: comptime is the first-class path, because it is the fast one. A sheet loaded at run time is an option for faster app development, such as reloading a sheet while the app runs, and takes the slower interpreter. The owner decided this on 2026-12-01. The same day the owner decided two more. A body may read the style it inherits through `ui.inherited()`, and its view runs again only when a value it read changes. And zui supports CSS's shared 3D space, `transform-style: preserve-3d`, extremely fast: elements of one 3D rendering context are split where they intersect and drawn back to front. The owner's game engine at `~/projects/gamedev/engine` splits polygons with a BSP tree in `src/csg.zig` and has its vector math in its `geom` module, and is the reference for that work.

On 2026-12-01 the owner answered seven more. zui is MIT, in `LICENSE`. It draws with the GLSL shader, compiled by the forge's glslang. It ships the nine icons it has and draws more as they are needed. What speaks to a screen reader is zui's own, written in Zig over D-Bus, with no AccessKit and no Rust. The native backend becomes a package of its own, but only once zui is stable. The Rust toolchain for the gpui side of the benchmark lives in `~/opt/rust-1.100.0` on the development machine, out of any session's scratch directory. And the patches that `.audit/patches/` held for zig-xkbcommon and freetype went into the forks, which live under `github.com/gro-a-tog` since the account was renamed from `gro-old`.

On 2026-12-01 the owner decided how zui picks a GPU and how it draws CSS's 3D planes. zui draws on the main GPU and falls back to the integrated one, since most PCs and laptops now have a good integrated GPU: `selectDevice` in `src/backend/vulkan/ffi/vk.zig` ranks a discrete GPU over an integrated one, and that over anything else. The record shader measures a 3D plane with screen derivatives, which drew the wall of 1,000 planes in 97.6 µs of the RTX 2060's time against 117.8 µs for the inverse map, at up to 4 steps of 255 off on a nearly edge-on face where the inverse map kept 2. If that error shows, the inverse map comes back, and `.audit/probes/css-3d-vulkan/` has both.

On 2026-12-01 the owner also decided that zui runs on Wayland alone until the rest of this roadmap is done, and that X11 is built after it. The forge has no X11 or xcb library, so an X11 backend would be the first to take one from elsewhere.

## Decisions that wait for the owner

| Decision | What is known |
|---|---|
| Whether zui links the forge's FreeType in place of the system's. | The forge's `freetype` takes the options `png` and `hidden` since 2026-12-01, at the owner's word, so it decodes color emoji and keeps its functions to itself. The switch gains little alone: Fontconfig and HarfBuzz still load the system's FreeType, so it stays in the process. `.audit/probes/freetype/faults.md` has the evidence. |
