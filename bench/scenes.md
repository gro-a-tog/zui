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

Each side implements a variant the way a competent user of that library would
write it for speed. For `one-cell`, that means each row is a unit the library
can keep when it does not change: a cached view in gpui, a view in zui.
