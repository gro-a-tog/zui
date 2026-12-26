# Benchmark scenes

The benchmark builds the same user interface in zui and in gpui and compares
the CPU time each library needs to build one frame. This file defines the
scenes. An implementation of a scene in either library must match it exactly,
so that both sides do the same work.

## What one sample measures

One sample is the time to build one frame: from the change in application
state to a finished scene that a renderer could draw. It covers running the
application's view code, layout, hit-test bookkeeping, and painting into the
scene, including whatever sorting or batching the library does before it
hands the scene to its renderer. It excludes encoding GPU commands, GPU
execution, and presentation.

Both sides run headless, in a release build, at a scale factor of 1.0, in a
window of 1920 by 1080 logical pixels.

Every implementation prints, for each run, the number of rectangles its
finished scene holds, so that a run that skipped the work is visible.

## The grid scene

A column of rows. Each row holds cells. Every element is on screen.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Root | 1 | Column. Fills the window. Padding `root_pad` on all sides. Gap `gap` between rows. | Nothing. |
| Row | `rows` | Row. Fills the root's width. Height fits its cells. Padding `row_pad` on all sides. Gap `gap` between cells. | Background `#202020`. Corner radius 4. |
| Cell | `rows * cells` | Height `cell_h`. A cell with an even index in its row has no width of its own and takes an equal share of the row's free width. A cell with an odd index has width `fixed_w`. | Background from the color rule. Border 1 pixel, white. Corner radius 3. |

Sizes:

| Size | `rows` | `cells` | `cell_h` | `row_pad` | `gap` | `fixed_w` | `root_pad` | Elements |
|---|---|---|---|---|---|---|---|---|
| `small` | 50 | 20 | 12 | 2 | 2 | 48 | 8 | 1,051 |
| `large` | 100 | 100 | 6 | 1 | 2 | 8 | 8 | 10,101 |

The color rule gives the cell at row `r` and index `c` the opaque color whose
24-bit RGB value is `(r * 31 + c * 17 + v) mod 2^24`, where `v` is the cell's
version. Every version starts at 0. The variant says how versions change from
frame to frame, where `f` is the frame number.

A finished grid scene holds one rectangle per row and one per cell, unless a
library splits a rectangle into several for its own reasons. The printed
count says which.

## Styles

The table above is the `styled` grid. The `plain` grid is the same layout
with nothing but flat color: a cell has no border and square corners, and a
row has square corners.

The two exist because a library may do extra work for a border or a rounded
corner. gpui splits each such rectangle into several. Comparing both styles
shows how much of a result comes from that.

## Variants

| Variant | What changes between frames | What it shows |
|---|---|---|
| `rebuild` | Every cell's version is the frame number. | The cost of building a whole frame from nothing. |
| `one-cell` | One cell's version increases. The cell is number `f mod (rows * cells)`, counting row by row. | How much of the frame the library rebuilds when one small thing changes. |
| `text` | As `rebuild`, and each cell also shows the text `r<row>c<index>`, such as `r12c7`, in a 10 pixel sans-serif font with a line height of 12 pixels, on one line, clipped to the cell. Defined for the `small` size only, whose cells are as tall as the line. | The cost of text in a rebuilt frame. |
| `scroll` | No version changes. The grid is in a scroll container, as the next section says, and a mouse wheel over it scrolls it down by 3 pixels, or back to the top when 3 more would pass the end of its content. | The cost of a frame in which only a scroll offset changed. |

## The scroll container

In the `scroll` variant the root is a column that fills the window, with no
padding, and its one child is a scroll container that scrolls vertically.
The container fills the root's width, is 540 pixels high, and clips its
children. It takes the root's padding `root_pad` and gap `gap` from the grid
table, and the rows are its children. Both sizes run past its bottom edge:
the `small` grid's content is 914 pixels high and the `large` grid's 1,014,
so they scroll by at most 374 and 474. Elements below the container's edge
are part of the scene and are clipped, not left out. The container is one
element more than the grid table counts, and paints nothing.

The wheel turns at (960, 270), inside the container, between two frames. A
sample of `scroll` covers handing the wheel event to the library as well as
building the frame, because the event is the change in state. The library
keeps the scroll offset, so no application code needs to run.

A library may leave out of its scene the rectangles its clip hides
entirely, so the two sides count different rectangles for `scroll`, and
that is not a fault. gpui leaves them out as it inserts them into its scene
and counts what shows. zui keeps every rectangle under the clip and lets the
GPU's scissor cut it, so it counts the whole grid and hands the GPU more to
draw, which this sample of CPU time does not show.

Each side implements a variant the way a competent user of that library would
write it for speed. For `one-cell`, that means each row is a unit the library
can keep when it does not change: a cached view in gpui, a view in zui.

## The table scene

A virtual list of 100,000 rows of five cells, which a mouse wheel scrolls a
little between frames. Only the rows near what shows exist in a frame.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Root | 1 | Column. Fills the window. No padding. | Nothing. |
| List | 1 | Fills the root. Scrolls vertically and clips its children. Its content is 100,000 rows of 24 pixels, 2,400,000 pixels high, so it scrolls by at most 2,398,920. | Nothing. |
| Row | 100,000 in the content, 45 or 46 on screen | Row. Fills the list's width. Height 24. Padding 2 on all sides. Gap 2 between cells. Row `r` starts `24 * r` below the top of the content. | Background `#202020` on an even row and `#262626` on an odd one. |
| Cell | 5 in each row | Height 20. Each takes an equal share of the row's free width. | Background of the opaque color whose 24-bit RGB value is `(r * 31 + c * 17) mod 2^24`, for the cell at index `c` of row `r`. No border, square corners. |

The wheel turns at (960, 540) between two frames and scrolls the list down
by 40 pixels, or back to the top when 40 more would pass the end. A sample
covers handing the wheel event to the library and building the frame, as in
the grid's `scroll` variant. Nothing of the app's state changes.

A finished table scene holds the rectangles of the rows that show and of
their cells: six for each row that reaches into the window. A library may
build rows past the window's edges, and it clips or leaves out what does
not show.

Each side builds only the rows near what shows, the way a competent user of
that library would: `uniform_list` in gpui, `ui.scrollList` in zui with each
row a view. How many rows past the edges a side builds is its own choice.
zui declares one row past each edge and an overscan of eight more, so most
frames move an offset and run no body, and every fifth or sixth frame runs
the table's body and the bodies of the rows that came in. The two kinds of
frame cost different amounts, so zui reports each kind apart, as `inside`
and `past`. `zig-out/bin/zui-bench table <frames> <warmup>` runs it.

## The paragraph scene

One paragraph of 1,000 words in 50 runs, whose lines a width cuts, in a
column of a width the app keeps.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Root | 1 | Column. Fills the window. No padding. | Nothing. |
| Paragraph | 1 | Width 600, or 640 in every other frame of `warm`. Its runs lay out on lines as css-inline-3 lays out an inline formatting context, and break where Unicode allows. | Nothing of its own. |
| Run | 50 | Twenty words, the first of every run after the first with a space before it. 14 pixels. Run `r` is regular, bold, regular, italic, or bold, by `r % 5`. | A glyph for each character that is not a space, black, or `#B91C1C` for `r % 5 == 2`, or `#1D4ED8` for `r % 5 == 4`. |

Each word is two to nine letters from `a` to `z`. A generator seeded with
the frame's number picks them: the state starts at `seed * 2654435761 + 1`
modulo 2^32, each step is `state * 1103515245 + 12345` modulo 2^31, a word
takes a step for its length, `2 + state mod 8`, and a step for each letter,
`'a' + state mod 26`.

| Variant | What changes between frames | What it shows |
|---|---|---|
| `cold` | The words, seeded with the frame's number plus one, which no frame showed before. | The cost of a paragraph built from nothing: shaped, broken into lines, laid out and painted. |
| `warm` | The width, from 600 to 640 and back, which moves every line. | The cost of a paragraph laid out again from the shapes it kept. |
| `unchanged` | Nothing, and the app's code runs again: zui's body, and gpui's `render` after a notify. | The cost of a paragraph that the app declares again as it was. |

Each side writes the paragraph as a competent user of that library would:
`ui.openParagraph` with a `ui.write` for each run in zui, and a
`StyledText` with a `TextRun` for each run in gpui. A sample covers what
the variant changes reaching the library and the frame it builds.

The two sides shape with different fonts. zui's side runs on the testing
text stack, as the grid's `text` variant does: each character is a glyph
half the font size wide, and shaping costs next to nothing. gpui's side
shapes Liberation Sans with its own text system. So in `cold`, gpui's
sample holds shaping that zui's leaves out, and the two are no race. In
`warm` and `unchanged` neither side shapes, zui because its paragraph keeps
its shapes, gpui because its line layout cache answers.

zui prints its glyph records as the rectangles of its finished scene. gpui
prints its glyph sprites when it is built with `scene-census`, and no count
otherwise. Both print the lines of the last frame, which the fonts make
differ: about 100 in zui at 600 pixels, where each glyph is 7 pixels wide.
`zig-out/bin/zui-bench paragraph <cold|warm|unchanged> <frames> <warmup>`
runs it.

## The sheet scene

The large grid's 10,101 elements styled by a sheet read at run time,
which gives them every size, gap, color, border and corner. The elements
declare classes, and the root, the rows and the box of each row's cells
declare that they fill the width. Each row is a view, as in `one-cell`.

| Element | Count | Classes | What the sheet gives it |
|---|---|---|---|
| Root | 1 | `grid` | Padding 8, gap 2. |
| Row | 100, each the slot of a view | `row` | Padding 1, background `#202020`, corner radius 4. |
| Cells | 1 in each row, the first element of its view | `cells` | A row, gap 2. |
| Cell | 100 in each row | `cell`, `c<index mod 7>`, `hot` where `(row + index) mod 10` is 0, and `on` once a frame of `class` gives it | Height 6, border 1 pixel, corner radius 3, an equal share of the free width at an odd place and width 8 at an even one, and a background by its classes. |

`bench/zui/sheet.zig` holds the sheet. It puts its rules in two layers,
an `!important` one, `:nth-child()` on the cells and on the rows, a
descendant combinator from a row to its cells across views, and
`.cell:hover`.

| Variant | What changes between frames | What it shows |
|---|---|---|
| `apply` | The window drops its sheet between two frames, unmeasured, and the frame takes it again. A sample is `setSheet` and the frame after it. | The cost of styling every element from a sheet: matching, the cascade, layout and paint. |
| `class` | One cell gains or loses the class `on`, a different cell each frame. | How much a class change on one element costs: its row's body, the matching and cascade of that row, and its layout and paint. |
| `hover` | The pointer moves onto another cell, which `.cell:hover` colors. A sample covers handing the move to the library as well as the frame. | The cost of a hover over a rule, which rewrites two records and restyles nothing. |

A finished scene holds one rectangle per row and one per cell, 10,100.
gpui has no style sheets, so the scene has no gpui side, and `run.sh`
does not run it. `zig-out/bin/zui-bench sheet <apply|class|hover>
<frames> <warmup>` runs it, and `zig build bench-check` counts each
variant.

## The variables scene

A list of 24 messages whose sheet, `source` in `bench/zui/variables.zig`,
declares a hundred custom properties on the root and writes most values
with `var()`: 64 tones of a palette, and 36 properties named after what
they are for, 16 of which read others, some through `color-mix()`, and one
with `light-dark()`. Each message is a view.

| Element | Count | What it is |
|---|---|---|
| Page | 1 | A column that fills the window. |
| Message | 24 | A row, whose background a `:hover` rule sets. |
| Avatar, sender, words, chip | 1 each in each message, the sender and the words in a column of their own | Boxes with a color, a size and corners from the sheet, the chip with a border. |
| Tools | 1 in each message | A bar at its corner with a border and a shadow, which a rule shows where the message is hovered. |
| Tool | 4 in each bar | A box with a gradient. |

| Variant | What changes between frames | What it shows |
|---|---|---|
| `hover` | The pointer moves onto another message. A sample covers handing the move to the library as well as the frame. | What a restyle costs whose values were all computed before. |
| `accent` | The root declares another accent color, one that no frame before had. | What a change of a custom property costs that others are mixed from: every element computes its values again. |
| `typing` | A letter goes into a field under the messages, which the frame before emptied. A sample covers handing the letter to the library as well as the frame. The page is 1440 high in place of 1080. | What a key press costs in a page of many custom properties: the field's body and the root's run, and every property stays what it was. |

A finished scene holds 121 rectangles, and 6 more where a message is
hovered. gpui has no style sheets, so the scene has no gpui side, and
`run.sh` does not run it. `zig-out/bin/zui-bench variables
<hover|accent|typing> <frames> <warmup>` runs it, and `zig build
bench-check` counts each variant.

## The sizes scene

A card of 12 lines of text, whose paddings, gaps and marks the sheet sizes
in `em`, under a transition of its width or of its font size.

| Element | Count | What it is |
|---|---|---|
| Page | 1 | A column that fills the window. |
| Card | 1 | A column with a background, padding of 1 em and a gap of half an em. |
| Line | 12 | A row with padding of a quarter and half an em. |
| Mark | 1 in each line | A box of 1.25 em with a color and round corners. |
| Text | 1 in each line | Eight words. |

| Variant | What changes between frames | What it shows |
|---|---|---|
| `width` | The card's width, from 480 to 960 over 1000 seconds of the window's clock. | What a frame of a transition costs that lays out a view. |
| `font` | The card's font size, from 10 to 20 over the same time, and with it the card's width, which is 48 em. | What it costs on top that the sheet gives every element inside its values again and every text is shaped at another size. |

Each frame moves the clock by a second, and a sample is what the platform
does at a frame: the clock moved, the window's frame timers, and the frame.
No body runs. The scene checks the size that the last frame shows.

gpui has no style sheets and no transitions, so the scene has no gpui side,
and `run.sh` does not run it. `zig-out/bin/zui-bench sizes <width|font>
<frames> <warmup>` runs it, and `zig build bench-check` counts each variant.

## The hovers scene

A page of 200 elements that a sheet gives a transition, all of them at rest,
and the pointer that goes back and forth between two elements. The window is
800 by 1300 and works out what each frame changed.

| Element | Count | What it is |
|---|---|---|
| Page | 1 | A column that fills the window, with a gap of 4 and padding of 8. |
| Note | 2 | A box 32 high whose background a `:hover` rule sets, with no transition. |
| Mark | 1 in each note | A box of 16 by 16 that shows while the pointer is over its note, by its `opacity`. |
| Row | 40 | A row with a transition of its background, which nothing changes. Each is a view. |
| Button | 4 in each row | A box of 96 by 20 with a transition of its background and its opacity, which a `:hover` rule sets. |

| Variant | What a sample is | What it shows |
|---|---|---|
| `rest` | The pointer moves from one note to the other, and its frame. | What the restyles of a hover cost beside elements that could move and do not. |
| `fade` | The pointer moves from a button to the one in the next row, its frame, and the 10 frames of a sixtieth of a second each in which both fade over 150 ms. | What a hover costs that starts two transitions, to the last frame of them. |

No body and no layout runs. The scene checks that nothing moves at the end of
a sample and that the element under the pointer alone has the color of its
`:hover` rule.

gpui has no transitions that a change of state starts, so the scene has no
gpui side, and `run.sh` does not run it. zui's side is
`bench/zui/hovers.zig`. `zig-out/bin/zui-bench hovers <rest|fade> <frames>
<warmup>` runs it, where a frame is one sample, and `zig build bench-check`
counts each variant.

## The planes scene

A list of 12 rows in one view, each with a view mounted inside, and the
pointer that goes back and forth between two rows. The window is 480 by 640
and works out what each frame changed.

| Element | Count | What it is |
|---|---|---|
| List | 1 | A column that fills the window, with a gap of 2 and padding of 8. |
| Row | 12 | A row 40 high with a transparent border and a gradient, whose background a `:hover` rule sets. |
| Face | 1 in each row | A disc of 28 by 28, a view of its own. |
| Mark | 4 in each row | A box of 60 by 12, two of them inside another element. |

| Variant | What it shows |
|---|---|
| `flat` | What the hover costs in a list whose rows cannot move. |
| `rest` | The same with a transition of the `transform` on every row, which none starts. |
| `move` | What the hover costs when its rule moves the row by 2 px over 160 ms, to the last frame of the motion. |

A sample is the move of the pointer to the other row and the one back, each
with its frame, and in `move` with the 10 frames of a sixtieth of a second
after it. No body runs, and only the frame that starts a motion lays out and
paints. The scene checks that nothing moves at the end of a sample and that
the row under the pointer alone has the color of its `:hover` rule.

gpui has no transitions that a change of state starts, so the scene has no
gpui side, and `run.sh` does not run it. zui's side is
`bench/zui/planes.zig`. `zig-out/bin/zui-bench planes <flat|rest|move>
<frames> <warmup>` runs it, and `zig build bench-check` counts each variant.

## The gradients scene

A hundred dots whose backgrounds are gradients sized by a radius that moves
at every frame, with no change to the app's state after the first.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Root | 1 | Row that wraps. Fills the window. Padding 8, gap 8. | Nothing. |
| Dot | 100 | 96 by 96. | A gradient from the dot's color to transparent, whose size is the radius. The color is `#3B82F6`, `#10B981`, `#F59E0B`, `#B91C1C` or `#8B5CF6`, by the dot's index mod 5. |

The radius moves from 8 to 48 over 1000 seconds of the window's clock, and
each frame moves the clock by a second, so frame `f` shows
`8 + 40 * f / 1000`.

zui's side moves the radius from its sheet, in `bench/zui/gradients.zig`.
A registered `--r` of syntax `<length>` sizes each dot's
`radial-gradient(circle var(--r) at 50% 50%, <color>, transparent)`, a
transition of `--r` that runs for 1000 seconds moves it, and the root takes
the class that starts the transition before the first frame measured. A
sample is what the platform does at a frame: the clock moved, the window's
frame timers, and the frame. No body runs.

gpui draws no radial gradient, and has no style sheets. Its side moves the
radius from code, as an app does with gpui: each dot is a
`linear_gradient` from its color at 0 to transparent at the radius over 96,
the view keeps the radius, and each frame sets it and notifies the view,
which renders the hundred dots again. So gpui's sample holds a render of
the app's view, and zui's a restyle of each dot from the sheet. Both check
the radius that the last frame's dots show, zui from each dot's decor and
gpui from the scene's quads when it is built with `scene-stats`.

`zig-out/bin/zui-bench gradients <frames> <warmup>` and
`bench/gpui/target/release/gpui-bench gradients <frames> <warmup>` run it,
`run.sh` runs both with 300 frames after 30, and `zig build bench-check`
counts zui's.

## The light scene

A card that leans toward the pointer under a light that follows it, with no
change to the app's state.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Page | 1 | Fills the window. Padding 40, and a perspective of 800. | Nothing. |
| Card | 1 | A column of 480 by 320 with a padding of 24 and a gap of 8. | `#1C1F26` with round corners, and over it a light, a radial gradient of 240 pixels from `#3B82F6` to transparent. |
| Bar | 8 | As wide as the card allows and 16 high. | `#3A4151` with round corners. |

Each frame moves the pointer by 7 pixels along the card and 3 down it, from
the far edge back to the near one. The light's center goes where the pointer
is, and the card turns by up to 12 degrees about each axis.

zui's side is `bench/zui/light.zig`. Two registered custom properties give
the center of the gradient, and `animation-timeline` has four animations of
the sheet follow the pointer over the card, one for each property and one for
the turn about each axis. A sample is what a program does at a move: the
event, the window's frame timers, and the frame. No body runs and nothing is
laid out. The scene checks where the light of each frame is.

gpui draws no radial gradient, turns no element in space, and has no style
sheets. On its side the view hears the mouse, keeps its place, and renders
the card again with a `linear_gradient` that ends where the pointer is, and
the card does not lean. So gpui's frame draws less than zui's. It checks the
card's gradient when it is built with `scene-stats`.

`zig-out/bin/zui-bench light <frames> <warmup>` and
`bench/gpui/target/release/gpui-bench light <frames> <warmup>` run it,
`run.sh` runs both with 300 frames after 30, and `zig build bench-check`
counts zui's.

## The pictures scene

A window of animated pictures, each a picture of its own, where every
frame of the window shows the next frame of every picture, with no change
to the app's state.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Root | 1 | Row that wraps. Fills the window. Padding 8, gap 8. | Nothing. |
| Picture | 24 | 64 by 64. | An animated picture of 64 by 64 texels and 8 frames, drawn at its own size. Every texel of frame `f` of picture `p` holds the byte `16 p + f + 1` in each channel. |

Each frame of a picture shows for a tenth of a second, and each frame of
the window moves the clock by as much, so after `f` frames a picture shows
its frame `f mod 8`.

zui's side is `bench/zui/pictures.zig`. The window holds the pictures, the
body names each once, and the first frame draws them. A sample is what the
platform does at a frame: the clock moved, the step of the pictures, which
gives each picture's place in the atlas the texels of its next frame, and
the frame. The sample calls that step itself, `image.Store.step`, and not
`runFrameTimers`, which calls it in an app: the other steps of
`runFrameTimers` have nothing to do in this window, and a second caller of
it in the benchmark's program keeps the compiler from inlining it into the
gradients scene, whose count then rises by 2.28%
(`bench/compare.py 5008969 55a03f1 "gradients radius"` names
`LiveReaders.write`, `CustomMotions.stepLive`, `runFrameTimers` and
`Styles.movingElement`, each no longer inlined into `gradients.measure`). No body runs, nothing is laid out and nothing is painted, and
the run fails if a sample did any of them. The frame's draw goes to the
testing renderer, which keeps no texture.

gpui's `img` moves an animated image on only in an active window, and the
window of its headless platform is never active, so `img` would hold every
picture on its first frame. gpui's side, `bench/gpui/src/pictures.rs`,
therefore keeps each frame of a picture as an image of its own, and each
frame of the window sets the frame's number and notifies the view, which
renders the pictures again, each as an `img` of that frame. That is the
work `img` does when it moves on: it asks for an animation frame, which
notifies its view, and the view renders, lays out and paints every picture
again with the sprite of its frame. gpui's sample leaves out the read of
the clock and the compare with the frame's delay that `img` does for each
picture. Both sides check the frame that the pictures show after the last
frame, zui from each picture's playback and gpui from its view.

`zig-out/bin/zui-bench pictures <frames> <warmup>` and
`bench/gpui/target/release/gpui-bench pictures <frames> <warmup>` run it,
`run.sh` runs both with 300 frames after 30, and `zig build bench-check`
counts zui's. Three more arguments, `<pictures> <side> <frames of each>`,
give the window other pictures, and each line prints `peak_rss_kb`, the
most memory the process held.

## The seek scene

A path of views whose innermost holds a playing video with zui's controls,
where every frame moves the window's clock by a sixtieth of a second and
the seek bar moves with the video, with no change to the app's state.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Layer | `depth` | Column. Fills the window, or the rest of the layer around it. Padding 8, gap 8. | `#111318`. |
| Header | `depth` | Row at the top of each layer. Height 24. | `#1C1F26`. |
| Player | 1 | 640 by 400 in the innermost layer: the picture over a row of controls. | The picture, and the controls after `examples/player.css`. |

`depth` is the number of the app's views on the path, the root counted,
and the player's controls are one view more. `run.sh` runs depths 1 and 6:
a root that holds the player, and a path one deeper than a chat client's,
whose player sits under five views. The video is 500 made-up pictures of
640 by 360, one every 40 ms, so 20 seconds, and frame `f` shows it at
`f / 60` seconds.

zui's side is `bench/zui/seek.zig`. A sample is what the platform does at
a frame: the clock moved, the window's timers and frame timers, and the
frame. The time of the controls turns once a second, which lays out the
path once, and a frame in which it turns or a body runs is a turn frame,
counted apart from the samples and printed as `turn_*`. `second_ns` and
`second_instructions` are what a second of playing costs, every measured
frame summed over the seconds they span. The variant says how the bar
moves:

- `glide`: as the controls ship for a video shorter than ten minutes, by
  the slider's animation of the fill's width, which lays out every view on
  the path at every frame. The run fails when a sample lays out fewer
  tapes than there are views on the path, or runs a body.
- `step`: once a second, as the controls move the bar of a longer video
  (`glide_under` of zero), which runs the bodies of the controls and of
  the views around them at the turn and nothing between.
- `transform`: by a transform from the sheet. The fill is hidden, and the
  thumb, stretched over the track, grows by an animation of `scaleX()` over
  the video's length while the player is playing. The bar steps under it
  as in `step`, since a sheet cannot stop the fill's own animation of its
  width, which lays out the path even under `display: none`.
- `paused`: the video paused, which moves nothing and is the floor.

Each run checks the place the bar shows after the last frame against the
video's, within a frame and a pixel: the fill's width over the track's from
the records, or the scale of the thumb's plane for `transform`.

gpui has no video player and no style sheets. Its side,
`bench/gpui/src/seek.rs`, builds the same nesting of views around a view
that draws the player's box, an empty slot where the picture would be, and
a row of controls like zui's, a square standing for each glyph. Each
frame sets the place and notifies the player's view, as gradients.rs moves
its radius. gpui renders a notified view's ancestors again, so every view
on the path renders at every frame, and the run fails when one did not.
It implements `glide` alone: a gpui app whose bar steps or rests draws no
frame between turns, and gpui moves no div by a transform. Both sides
check the share of the track the bar shows after the last frame, gpui
from the scene's quads when it is built with `scene-stats`.

`zig-out/bin/zui-bench seek <variant> <depth> <frames> <warmup>` and
`bench/gpui/target/release/gpui-bench seek glide <depth> <frames> <warmup>`
run it, `run.sh` runs both with 300 frames after 30, and
`zig build bench-check` counts zui's.

## The blocks scene

A thousand blocks in block flow, laid out again at every frame because the
width they lay out in changes, with no change to the app's state.

| Element | Count | Layout | Paint |
|---|---|---|---|
| Container | 1 | A block, 800 wide in an even frame and 801 in an odd one. Its height is its content. | Nothing. |
| Block | 1000 | A block 20 high, with a top margin of 10 and a bottom margin of 6, which collapse between siblings. Every third, from the third on, is half as wide as the container and centered by `auto` margins, and the others fill it. | Nothing. |

A block stands 30 below the one before it, since the margins between two
blocks collapse into the larger, 10. A half block of an odd width puts its
edges on whole pixels, so at 801 it is 401 wide and starts at 200. No
scene laid out block flow until this one, and from 2026-12-01 the cost of
a layout of this page rose by 57% with no check to see it.

zui's side is `bench/zui/blocks.zig`. The container is the view's root, in
a window whose width the sample sets to the frame's before it draws the
frame. A sample is the new width and the frame: layout, paint and compose,
and no body, which the run fails on, as it fails on a frame that laid
nothing out. After the last frame it checks that every block stands where
the table says, and prints `places_match`.

gpui's headless window keeps the size it opened with, so its side,
`bench/gpui/src/blocks.rs`, keeps the container's width in the view, and
each frame sets the next width and notifies the view, which renders the
thousand blocks again, as gpui renders a window's views again when it
resizes. Each element is a `div` that `Styled::block` makes a block, so
Taffy lays them out with collapsing margins. gpui's sample holds
the render of the view, Taffy's layout and the paint. One more frame after
the measured ones, in the last one's width, keeps where the blocks went
with `on_children_prepainted`, so that the measured frames carry no
listener, and gpui prints `places_match` from it too.

`zig-out/bin/zui-bench blocks <frames> <warmup>` and
`bench/gpui/target/release/gpui-bench blocks <frames> <warmup>` run it,
`run.sh` runs both with 300 frames after 30, and `zig build bench-check`
counts zui's as `blocks resize`.

## The damage scene

A page of another scene in a window that works out what each frame changed,
which is the damage a renderer draws. The windows of the other scenes work
out no damage, and those of every renderer do, so only this scene and the
messages scene count what it costs a frame: comparing what a view painted
with what it was drawn with, and knowing how far its texts draw.

The view's body runs again at every frame. The window is 800 by 1200.

| Variant | What the view holds | What changes between frames | What the damage is |
|---|---|---|---|
| `rows` | The grid of `text`, with 10 rows of 6 labelled cells, `plain`. | The color of one cell, a different cell each frame. | That cell. |
| `paragraph` | The paragraph of the paragraph scene. | Its width, 600 or 640, as in `warm`. | The whole view, since more glyphs differ than damage names one by one. |

The pages are the other scenes' own. A second page that opened a paragraph
would move the count of the paragraph scene, since the compiler inlines a
function of zui into its one caller and not into two.

gpui keeps no damage and draws the whole window at every frame, so the scene
has no gpui side, and `run.sh` does not run it. After each frame zui's side,
`bench/zui/damage.zig`, checks that the damage is what the table says, and
prints `damage_matches`. `zig-out/bin/zui-bench damage <rows|paragraph>
<frames> <warmup>` runs it, and `zig build bench-check` counts each variant.

## The messages scene

A list of 12 messages on a surface with a `backdrop-filter`, in a window of
800 by 1300 that works out what each frame changed. Each message is a view
with a paragraph of 60 words, the paragraph scene's words cut short, and a
bar of 6 tools on its corner. The sheet hides the bar and shows it, and
colors the message, by `:hover`. Each tool holds an icon and has a
transform that moves nothing, a `perspective()` around no move, so that it
draws flat.

Every frame moves the pointer from one of two messages next to each other to
the other. It restyles both, paints both again with their paragraphs, and
runs no body and no layout. The window holds an effect group, the surface's,
and no plane.

gpui keeps no damage, as the damage scene says, so the scene has no gpui
side, and `run.sh` does not run it. zui's side, `bench/zui/messages.zig`,
checks that each frame damages both messages and that the last shows one
bar, at the message under the pointer, and prints `frames_match`.
`zig-out/bin/zui-bench messages <frames> <warmup>` runs it, and `zig build
bench-check` counts it as `messages hover`.
