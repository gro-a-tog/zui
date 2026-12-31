# Working in this repository

zui is a GPU user interface library in Zig. It takes its state model and its
scene from gpui and its way of declaring a frame from dvui. `docs/design.md`
has the shape and the reasons, and `docs/roadmap.md` has the plan and the
open decisions. This file holds the rules the code cannot tell you.

## Zig master is the only Zig

The project follows Zig master and never pins a version. The compiler is
rebuilt from master often, sometimes during a session.
Remembered Zig is stale here:

- `@cImport` is gone, and so is `b.addTranslateC`. Translate headers in the
  build with the `Translator` of the package translate-c.
- `std.Build` keeps `modules`, `root` and the other fields of a package in
  `b.package`, and a package configured two ways needs `b.createNamespace()`.
- The managed hash maps are gone. Write `std.hash_map.Auto` and
  `std.array_hash_map.String` and their kin, start them from `.empty`, and
  pass the allocator to each call.
- `std.builtin` is `std.lang`, and optimize modes are `.debug`, `.safe`,
  `.fast` and `.small`.
- `packed` is `bitpack`. A `bitpack struct` needs an explicit backing
  integer to sit in an `extern struct`.
- `**` is gone. Use a typed `@splat`.
- `@intFromEnum` is `@backingInt`, and `@enumFromInt(i)` is
  `@fromBackingInt(@intCast(i))`.
- Mixed operators need parentheses: `(x & mask) + 1`, `(a or b) and c`.
- `std.debug.assert` is `std.safety.assert`.
- `@typeInfo` gives parallel slices such as `field_names` and
  `field_types`, and `@Type` is `@Struct`, `@Enum`, `@Int` and their kin.
- `{}` prints fields and never calls `format`. Write `{f}` for `format`,
  `{t}` for a tag or error name, `{?d}` for an optional.
- Files, sockets, clocks, sleeping and locks are in `std.Io`, passed as an
  `io` value. `std.posix` has few wrappers left, and `std.time.Timer` and
  `std.Thread.Mutex` are gone.
- `std.ArrayList` is unmanaged: `.empty`, and the allocator on each call.
- `main` takes `init: std.process.Init`.

The installed std is the source of truth (`zig env` prints `std_dir`). Study it
before every write to a Zig file, find the std code that does the same kind
of thing, and model yours on it. When a name is missing, it was renamed or
removed on master. Find what replaced it in Zig's history.

## Name things the way std does

- Group with namespaces: `zui.scene.Record`, `zui.text.Font`. A prefix on a
  name (`zuiWindow`) is a defect, and the linter rejects it.
- Functions are camelCase and verb-first, booleans read `isX`, `hasX` or
  `wasX`, namespaces and values are snake_case, types are TitleCase, and a
  field is snake_case even when it holds a type.
- Use std's interfaces where they fit: `std.mem.Allocator`, `std.Io`, a
  `format` method that takes `*std.Io.Writer`, `std.log`.
- Pass context. zui has no global window, no global `io`, and no mutable
  default.

## Comments

Comments follow std's. A doc comment states the contract in one to three
lines: what the declaration does or returns, who owns memory, what its
errors mean. An inline comment says why when the code cannot: a
specification section, a constraint of a platform or library, an
invariant. History, dates, incidents and the paths of notes outside the
code belong in commit messages, since a reader of the code cannot use
them.

## Speed is the point

zui exists to build a frame faster than gpui. These rules keep it so.

- **Work follows what changed.** A view's body runs only when its props
  hash changes or an event, wake or timer targets it or a descendant. Hover,
  pressed and focus looks, scrolling, and transitions run no app code.
  `docs/design.md` states the rule in full. Keep it true.
- **A steady frame allocates nothing.** Per-frame lists keep their capacity.
  The guard is a test that wraps the allocator in
  `std.testing.FailingAllocator` and compares its counts across a warm frame.
- **No commit makes a frame cost more by accident.** `zig build
  bench-check` counts the instructions of every scene of the benchmark and
  fails when one costs more than 0.1% over `bench/baseline.zon`. Run it
  before a commit, and again with `-Dvideo`, which checks against
  `bench/baseline-video.zon`: a build that plays video links FFmpeg and
  with it libc, which counts more in most scenes though none shows a
  video. A raise of the baseline is the maintainer's decision, made before
  the commit that records it with `-Dupdate`. A gain goes in with
  `-Dgains`, which writes each scene's lower count and so no cost that
  crept in under the tolerance beside it.
- **A feature costs nothing where it is not used.** A sheet, a scene or an
  element that uses none of a feature runs none of its code and carries
  none of its data. Put its work behind what the sheet sets
  (`rules.sets`), in the extended copy of the restyle, which `isExtended`
  in `src/css/cascade/Styles.zig` picks only for a view that needs it, or
  out of line, as a rare group or a value of its own, never as a field
  that every element computes, copies or compares. The benchmark's sheet
  uses no feature added since it was written, so a raise of a sheet scene
  is such a cost or a cost to every sheet, and either way the maintainer's.
- **Speed is how the program runs.** The measures are what a built zui
  program does: the instructions and time of a frame, start-up, memory and
  idle. Build and compile times are no measure and no goal, and no tool
  times a build: `bench/run.sh` and `bench/run-web.sh` build every binary
  before their rounds, and `bench-check` counts inside the frames.
- **A number needs its evidence.** A change on the frame path, which is
  declare, lay out, paint and compose, runs the benchmark in `bench/` before
  and after. Report the median, the range, the number of runs, and what
  limits the result. One run is a ballpark, and say so. A claim about
  instructions covers every scene, since a change can leave one scene alone
  and slow another.
- **Name what moved a count.** When a scene costs more, or a commit raises
  the baseline, run `bench/compare.py` on the commit before and the commit
  after: it builds each, runs the scenes under callgrind, and prints each
  function's instructions per frame on both sides, sorted by how much its
  own count changed. `--patch` sets a commit against itself with a patch
  applied. Name the functions it puts first in the report or the commit.
  `bench/steady.py` shows that each scene counts the same however it is
  run, `bench/latency.py` times a click to the screen on zui and on gpui,
  and Ctrl+Shift+F12 lays the cost of each frame over a running window. No
  check runs them, since they take minutes and need valgrind, Rust or a
  compositor, so using them is a judgment call.

## Interfaces, C, and libraries

Reach first for concrete types, typed callbacks and comptime generics. Ask
the maintainer before either of these two, and say why nothing else works:

- A runtime interface. The linter flags a `VTable` struct and a `vtable`
  field. An approved one carries the disable comment with its reason.
- Raw C outside an FFI directory. `@ptrCast`, `@alignCast`, `@constCast`,
  `anyopaque`, `[*c]T` and translated headers belong in a directory whose
  `zlinter.zon` turns `no_c_outside_ffi` off, behind typed wrappers. Each
  backend keeps one, such as `src/backend/vulkan/ffi/`.

**Libraries come from the project's repositories.** The project keeps
forks of Zig libraries on Zig master at `https://github.com/gro-a-tog`.
Before you write a codec, a binding, a data table or a parser, look there.
If one of them does the job, use it and write none of it by hand. Fetch it
by commit, and prove in a scratch directory that it builds with the
installed compiler before you depend on it. If it does not build, say so
with the compiler's errors and a patch for the maintainer, who applies it to
the fork. Ask the maintainer before a library from anywhere else.

## Proof

A change is done when you have run it and seen it work.

Run `zig build test` and `zig build lint`. The second runs the linter
over every Zig file in the repository and, beside it, the repository's own checks.
`lint/README.md` explains each rule and each check, and why it is on or off.
`zig build lint` does not run the longer steps, so run them before a commit
too: `zig build reftest`, `zig build programs`, `zig build wpt -Dwpt-quick`,
and `zig build bench-check` without and with `-Dvideo`.

Prove a change that a user can see or touch in a window, inside the
isolated compositor of `tools/compositor/`, never on your desktop.
`compositor.sh start` runs a program as the only client of a
headless compositor, `inject.py` sends it pointer and keyboard input, and
`compositor.sh settle` saves a picture once the window has drawn.

## Commits

Write the subject in the imperative and the body as whole sentences in
active voice, saying why. Leave out AI attribution lines. The branch is
`master`.

## Rules and what enforces them

Each rule above has something behind it, or it is a judgment call. When a
rule in the second table is broken twice, move it up: make the mistake
impossible, or add a check to `zig build lint` whose message names the file
to change. When the maintainer corrects you, fix the mistake and add the rule
here, with what enforces it. Drop a rule once its mistake cannot happen.

A directory that would need a list of its files keeps none: the build lists the pages of `tests/reftest/` from their directories and the programs of `examples/` from their files. A change adds its file or directory and edits no index, so no rule is needed for it. Until 2026-12-02 `build/native.zig` kept the examples in a list by hand: about twenty-five lanes each added a line to it, and nine merges went through it.

| Rule | What fails when it is broken |
|---|---|
| The benchmark times the source as it is. | `bench/run.sh` builds zui's binary before the rounds and refuses a gpui binary older than its source. |
| Write the Zig that master compiles. | The compiler. `no_deprecated` fails a name std marks deprecated. |
| Name things as std does, with no prefix. | `declaration_naming`, `function_naming`, `field_naming`, `file_naming` and `no_name_prefix`, over every Zig file. |
| No runtime interface without approval. | `no_unapproved_vtable`. |
| Raw C stays in an FFI directory. | `no_c_outside_ffi`. |
| zui and its app take no Rust software. Rust lives only as a rival that zui is measured against, under `bench/`, and only a benchmark step builds it. | `lint/checks/no-rust.sh`, which fails on a Rust source, a cargo manifest, lock or toolchain file anywhere else, and on a build file that runs cargo or rustc or fetches a crate. Agents offered Rust twice while the rule lived only in `docs/roadmap.md`: AccessKit for the screen reader on 2026-12-01, and vodozemac for the Matrix client's encryption on 2026-12-02. An answer that recommends a Rust library is the same mistake, and no check reads an answer. |
| Meniscus is a product of the CSS engine and general enough for any program to use. zui draws it by no special case: build the general CSS feature it needs by its specification, and keep Meniscus's values in its sheets and reference pages. | `lint/checks/no-meniscus-in-code.sh`, which fails when a file under `src/` or `build/` names Meniscus. A default that copies one of its values without its name is the same mistake, and only a reader sees it. The rule dates from 2026-12-02 (`docs/roadmap.md`). |
| A steady frame allocates nothing. | The test "a warm frame allocates nothing" in `src/Window.zig`. |
| A project that fetches zui can build it, so the build reads only files that `.paths` of `build.zig.zon` names. | `lint/checks/package.sh`. |
| No commit makes a scene of the benchmark cost more instructions per frame than its baseline allows. | `zig build bench-check`, without and with `-Dvideo`, each against its own baseline, `bench/baseline.zon` and `bench/baseline-video.zon`. `zig build lint` does not run it. |
| A report of zui's speed, memory or idle cost puts gpui's number beside zui's, and beside Electron's and Tauri's where the measure has them. | `bench/run.sh` times gpui's frames beside zui's, and `bench/run-web.sh` runs gpui's windows as a side of every start-up, memory and idle round, so every result file holds gpui's numbers and `bench/web/summarize.py` sets gpui against zui. gpui has stood in every report since 2026-12-01. |
| A test binary runs each time it is asked and prints its count. | `lint/checks/test-runs.sh`, which refuses a test run that does not go through `build/tests.zig`. |
| No tracked file names a path in an agent session's scratch directory, which is emptied when the session ends. | `lint/checks/no-scratch-paths.sh`. |
| A picture taken after an input shows the window's reaction to it, not the window before it. | `compositor.sh settle` of `tools/compositor/`, which after an input that `inject.py` counted waits for the picture to differ from the one it last saved before it looks for a still picture. On 2026-12-03 lane text-decoration's settle after a click returned in under a second with the picture from before the click, and its report said the click worked. |
| A window of a proof, and a test run that sets a variable, reach no desktop display and no desktop session bus. | `tools/compositor/compositor.sh` gives its clients a runtime directory of their own, no desktop display and no session bus address. A test run that sets a variable takes the environment Zig cached when the build was configured, so `setVariable` and `removeVariable` of `build/tests.zig` give it a display and a session bus that nothing serves, and `lint/checks/run-env.sh` makes them the only way to set one. |
| A commit passes the reference pages and builds every program, not only the tests. | `zig build reftest` and `zig build programs`, which `zig build lint` does not run. The pages give the same pictures on a loaded machine as on an idle one, since neither side of their harness reads the wall clock between a page's input and its snapshot. `programs` finds every executable a step installs, so a new program needs no list. On 2026-12-02 lane wayland-follow's draw asked the backend for a platform that the reference harness's backend has not, and the pages stopped compiling while every check that ran at its landing passed. The same day lane paint-gaps made a shadow's blur `f16`, and `vulkan-demo` stopped compiling unseen until a proof of lane profiling built it. |
| No commit loses a CSS test of web-platform-tests that zui passed, a reference test, one that compares positions or a crash test. Since 2026-12-10 zui may not regress on any specification. | `zig build wpt -Dwpt-quick`, which `zig build lint` does not run. It runs every test that `tests/wpt/passes.txt` records, which marks each that compares positions and each crash test, and fails naming each one that no longer passes. A change that makes a test pass records it with `zig build wpt -Dwpt-gains`. A line leaves the record only by the maintainer's word, and goes to `tests/wpt/waiting.txt` under what it waits for. `lint/checks/wpt-waiting.sh` fails a test there that has no reason or that passes again. On 2026-12-10 the `font` shorthand lost fourteen tests that had passed only because zui ignored `font`, and the maintainer parked them there. |
| A record that `Ui.append` keeps beside an element only when a predicate of `style.Box` says so (`isTarget`, `hasDecor`, `hasRareLayout`, `isGrid`, `hasTransform`, `isPositioned`) is kept for every field its `init` reads, since a sheet may later need what the body declared. | The test "a field that changes a box's record is one whose predicate keeps the record" in `src/Tape.zig`, which changes each field of `Box` from its default and fails, naming the field, the record and the predicate, when the record changes and the predicate leaves it out. On 2026-12-02 a cell whose display a sheet set lost the spans its body declared, since `isFlexbox` named no span, and the test then found six more such fields. |
| A struct that every element pays for, `style.Box` and the cascade's `Style`, keeps a group that most elements leave unset out of line. So do `Tape.RareLayout`, which every element with a layout past the plainest keeps, and the cascade's `Value`, which every declaration carries. Each changes size only in a commit that sets its recorded size and says why. | A compile-time check beside each, `box_size` in `src/style.zig`, `rare_layout_size` in `src/Tape.zig`, and `style_size` and `value_size` in `src/css/cascade/Style.zig`, whose errors say to keep such a group out of line or name the rule that a feature costs nothing where it is not used. Seven lanes grew `Box` inline to 888 bytes on 2026-12-01 and 2026-12-02, some under the benchmark's tolerance of 0.1% and some with a raise of the baseline. On 2026-12-09 lane property-wiring put the `calc-size()` mark in the value of every width and height, which every sheet then paid for. |
| A header in front of a value whose type its holder cannot name, such as `view.Header`, names the type by `type_tag.of(T)` of `src/type_tag.zig`, never by a function pointer, since a release build folds into one the functions whose code is the same. | `lint/checks/no-function-identity.sh`, which refuses a comparison with a function's address, and the test of `src/type_tag.zig`, which `zig build test` also runs in the fast mode. `view.Instance(V).owns` named a view's type by `header.freeFn == &free` and `element_state.Instance(T).owns` copied it; under `-Doptimize=fast` on 2026-12-08 the inspector's tests took a view of one type for a view of another while every debug test passed. |

| Rule | Why nothing can check it |
|---|---|
| Study std before a write, and name the std file you followed. | Only a reader can tell a model from a guess. |
| Take a library from the project's repositories before writing its job by hand. | No check knows that a library exists. |
| A C library built by Zig and its Zig bindings live in two of the project's repositories: `<name>` is the build, which holds no bindings, and `zig-<name>` is the bindings, which fetch the build. A project that needs the library only under something else then fetches the build alone. | The repositories lie outside this one, so no check here reads them. On 2026-12-10 a plan put the bindings into `ffmpeg` beside the build, and the maintainer split them into `ffmpeg` and `zig-ffmpeg`. |
| Work follows what changed. | Tests read the frame counters for the cases someone thought of. A new path that runs app code needs a new test. |
| A report of zui's readiness counts no gap for Zig itself: not that Zig is before 1.0, and not that zui follows master. | Only a reader can tell a gap of zui's from one of its language. On 2026-12-02 an answer to how close zui is to gpui listed Zig's maturity among the gaps, and the maintainer ruled that Zig will reach 1.0 and be stable, so it does not count. |
| Speed means how a built zui program runs, never how long it takes to compile. | The tools time only built programs, but what to measure and optimize is a judgment. On 2026-12-02 lane speed-reclaim weighed build times, and the maintainer ruled that only how the program runs counts. |
| An answer that says what zui draws, has or lacks rests on the file that shows it, read for that answer, and names the file. | No check reads an answer. On 2026-12-11 an agent told the maintainer, who was weighing an SVG library on it, that zui's scene draws paths on the GPU and that a resize would redraw one with no rasterizing, and sized a CPU renderer as new to zui. `scene.Record.Kind` has no path, `src/path/element.zig` rasterizes one through FreeType into the glyph atlas at each size, and `src/software/` draws a frame on the CPU. The agent found it three answers later, on reading the scene to size the work. |
| A number in a report needs its evidence. | Instruction counts are checked, but a timing claim is run only when someone runs it, and a loaded machine makes a threshold on time lie. A lane reported its cost on one scene while it slowed another by 5.8%, which the speed guard found. |
| A window proof runs inside the isolated compositor, never on the user's desktop. | `tools/compositor/compositor.sh` keeps its clients off the desktop, but nothing checks a program started without it. On 2026-12-01 an agent that mistook a path for a command opened four windows on the user's desktop. |
| A raise of the benchmark's baseline is the maintainer's decision, made before the commit that records it. | `zig build bench-check -Dupdate` records any count, so no check can tell an approved raise from another. Between 2026-12-08 and 2026-12-09 five lanes raised the sheet scenes by 0.15% to 0.73% each, mostly for features the benchmark's sheet does not use, and only a lane sent to win cost back brought them down. |
| A commit message says why, in whole sentences, and carries no AI attribution line. | Only a reader can tell whether a message says why, and no check in the repository reads a message. |
