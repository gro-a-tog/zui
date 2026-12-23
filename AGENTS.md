# Working in this repository

zui is a GPU user interface library in Zig. It takes its state model and its
scene from gpui and its way of declaring a frame from dvui. `docs/design.md`
has the shape and the reasons, `docs/roadmap.md` has the plan and the
decisions that wait for the owner, and `docs/research/` has how gpui and dvui
work. This file holds the rules the code cannot tell you.

## Zig master is the only Zig

The project follows Zig master and never pins a version. The compiler on
this machine is rebuilt from master often, sometimes during a session.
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

`docs/research/zig-master.md` has each of these with its evidence. The
installed std is the source of truth (`zig env` prints `std_dir`). Study it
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
- **No landing makes a frame cost more by accident.** `zig build
  bench-check` counts the instructions of every scene of the benchmark and
  fails when one costs more than 0.1% over `bench/baseline.zon`. `land.sh`
  runs it, and again with `-Dvideo` against `bench/baseline-video.zon`:
  a build that plays video links FFmpeg and with it libc, which counts
  more in most scenes though none shows a video. A raise of the baseline is the owner's decision: the commit hook
  refuses one unless the message carries `Raise-approved-by: the owner on
  YYYY-MM-DD`, which the lander adds once the owner approves. A gain goes
  in with `-Dgains`, which writes each scene's lower count and so no cost
  that crept in under the tolerance beside it.
- **A feature costs nothing where it is not used.** A sheet, a scene or an
  element that uses none of a feature runs none of its code and carries
  none of its data. Put its work behind what the sheet sets
  (`rules.sets`), in the extended copy of the restyle, which `isExtended`
  in `src/css/cascade/Styles.zig` picks only for a view that needs it, or
  out of line, as a rare group or a value of its own, never as a field
  that every element computes, copies or compares. The benchmark's sheet
  uses no feature added since it was written, so a raise of a sheet scene
  is such a cost or a cost to every sheet, and either way the owner's.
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
the owner before either of these two, and say why nothing else works:

- A runtime interface. The linter flags a `VTable` struct and a `vtable`
  field. An approved one carries the disable comment with its reason.
- Raw C outside an FFI directory. `@ptrCast`, `@alignCast`, `@constCast`,
  `anyopaque`, `[*c]T` and translated headers belong in a directory whose
  `zlinter.zon` turns `no_c_outside_ffi` off, behind typed wrappers. Each
  backend keeps one, such as `src/backend/vulkan/ffi/`.

**Libraries come from the owner's forge.** The owner keeps forks of Zig
libraries on Zig master at `https://github.com/gro-a-tog`. Before
you write a codec, a binding, a data table or a parser, look there. If the
forge has a library for it, use that and write none of it by hand. Fetch it
by commit, and prove in a scratch directory that it builds with the
installed compiler before you depend on it. If it does not build, say so
with the compiler's errors and a patch for the owner, who applies it to the
fork. Ask the owner before a library from anywhere else.

## Proof

A change is done when you have run it and seen it work. The `verify-zui`
skill in `.claude/skills/` has the steps, the helper scripts, and the map of
what to drive. A change that adds something a user can touch adds its file
to that map, with commands that were run.

Run `zig build test` and `zig build lint`. The second runs the linter
over every Zig file in the repository and, beside it, the repository's own checks.
`lint/README.md` explains each rule and each check, and why it is on or off.

## Commits

Write the subject in the imperative and the body as whole sentences in
active voice, saying why. Leave out AI attribution lines. The branch is
`master`.

The hooks in `.githooks/` refuse a message that breaks the last rule. Git
runs them once `core.hooksPath` points at them, and `doctor.sh` of the
`verify-zui` skill fails with the command when it does not.

## Rules and what enforces them

Each rule above has something behind it, or it is a judgment call. When a
rule in the second table is broken twice, move it up: make the mistake
impossible, or add a check to `zig build lint` whose message names the file
to change. When the owner corrects you, fix the mistake and add the rule
here, with what enforces it. Drop a rule once its mistake cannot happen.

A directory that would need a list of its files keeps none: `docs/research/`, `.audit/patches/` and the verification map say in one sentence that each file there is one entry, and the build lists the pages of `tests/reftest/` from their directories and the programs of `examples/` from their files. A lane adds its file or directory and edits no index, so no rule is needed for it. Until 2026-12-02 `build/native.zig` kept the examples in a list by hand: about twenty-five lanes each added a line to it outside their fences, nineteen briefs had to fence it, and nine merges went through it.

| Rule | What fails when it is broken |
|---|---|
| The benchmark times the source as it is. | `bench/run.sh` builds zui's binary before the rounds and refuses a gpui binary older than its source. |
| Write the Zig that master compiles. | The compiler. `no_deprecated` fails a name std marks deprecated. |
| Name things as std does, with no prefix. | `declaration_naming`, `function_naming`, `field_naming`, `file_naming` and `no_name_prefix`, over every Zig file. |
| No runtime interface without approval. | `no_unapproved_vtable`. |
| Raw C stays in an FFI directory. | `no_c_outside_ffi`. |
| zui and its app take no Rust software. Rust lives only as a rival that zui is measured against, under `bench/` or `.audit/probes/<lane>/`, and only a benchmark step builds it. | `lint/checks/no-rust.sh`, which fails on a Rust source, a cargo manifest, lock or toolchain file anywhere else, and on a build file that runs cargo or rustc or fetches a crate. Agents offered Rust twice while the rule lived only in `docs/roadmap.md`: AccessKit for the screen reader on 2026-12-01, and vodozemac for the Matrix client's encryption on 2026-12-02. An answer that recommends a Rust library is the same mistake, and no check reads an answer. |
| Meniscus is a product of the CSS engine and general enough for any program to use. zui draws it by no special case: a lane builds the general CSS feature it needs by its specification, and Meniscus's values stay in its sheets and reference pages. | `lint/checks/no-meniscus-in-code.sh`, which fails when a file under `src/` or `build/` names Meniscus. A default that copies one of its values without its name is the same mistake, and only a reader sees it. The owner set the rule on 2026-12-02 (`docs/roadmap.md`). |
| A steady frame allocates nothing. | The test "a warm frame allocates nothing" in `src/Window.zig`. |
| A build step has an entry in the verification map. | `lint/checks/steps-in-map.sh`. |
| A project that fetches zui can build it, so the build reads only files that `.paths` of `build.zig.zon` names. | `lint/checks/package.sh`. |
| No landing makes a scene of the benchmark cost more instructions per frame than `bench/baseline.zon` allows, unless the owner approved a raise of the baseline in the commit that causes it. | `zig build bench-check`, which `land.sh` runs beside the tests and the linters, without and with `-Dvideo`, each against its own baseline, `bench/baseline.zon` and `bench/baseline-video.zon`, and `.githooks/commit-msg` with `baseline.sh`, which refuses a commit that raises a scene of either over every parent's count, and on master a landing that raises one over master's, unless its message carries `Raise-approved-by: the owner on YYYY-MM-DD`. A commit that only records the counts of another compiler or CPU passes. Between 2026-12-08 and 2026-12-09 five lanes raised the sheet scenes by 0.15% to 0.73% each, each with a reason its brief allowed and mostly for features the benchmark's sheet does not use, and only a lane sent to win cost back brought them down. |
| A report of zui's speed, memory or idle cost puts gpui's number beside zui's, and beside Electron's and Tauri's where the measure has them. | `bench/run.sh` times gpui's frames beside zui's, and `bench/run-web.sh` runs gpui's windows as a side of every start-up, memory and idle round, so every result file holds gpui's numbers and `bench/web/summarize.py` sets gpui against zui. The owner asked for gpui in every report on 2026-12-01. |
| A test binary runs each time it is asked and prints its count. | `lint/checks/test-runs.sh`, which refuses a test run that does not go through `build/tests.zig`. |
| A lane's build output does not outlive its landing. | `.audit/swarm/clean.sh`, which `land.sh` runs before each landing: it deletes the caches and build folders, at any depth, of every worktree whose lane has landed and of the lane it lands, and from every cache in the main checkout, nested ones included, the artifacts no build has written for two days. Under 60 GB free, it deletes those no build has written for three hours, from the main checkout and from every lane's worktree, and under 30 GB those no build has written for an hour: the disk filled on 2026-12-02 with 46 GB in the main checkout's caches written within the day, and again that afternoon with six lanes' caches at 22 to 26 GB each. On 2026-12-03 zig died of SIGBUS with 826 MB free while `land.sh` built transform-context, whose own worktree held 33 GB that nothing would use again. `.audit/swarm/guard.sh`, which `land.sh` and `overlap.py` start, runs it whenever under 30 GB are free while a lane is left to land, looking every 30 seconds, since five lanes once took the disk from 45 GB to 1.8 GB between two landings. When an hour's cut leaves under 30 GB, it deletes what no build has written for 30, 10 and then 2 minutes, until 30 GB are free: on 2026-12-08 fourteen running lanes took the disk from 21 GB to 4 GB in four minutes, no artifact was an hour old, and three runs freed nothing. While under 60 GB are free, every zig-out loses its files by the same ages, and `zig build programs` installs nothing: when the disk filled again that afternoon, each lane's zig-out held about 10 GB of Debug programs that its cache held too. A checkout where a build runs, which is one where a process of the compiler or of a build's maker works, keeps its caches and its zig-out through every cut by age until under half the floor, 15 GB, are free, and `.audit/swarm/test.sh` shows it with a stand-in for a build: Zig marks no output as in use, and on 2026-12-12 the guard cut by age fourteen times with 22 to 29 GB free, which took generated files from the main checkout under `zig build programs` of the landing of text-area and under the build step of text-select's recipe, and each time the answer was to run the build again. On 2026-12-15 Zig master's `zig build` began to hand its process to the build's maker, a program in Zig's cache that starts the compiler only to compile, and the guard cut the main checkout under the landing of notify-picture with 26 to 28 GB free, which failed its reference pages and its programs. Under the floor, before any cut of zui's own, it deletes whole each idle `.zig-cache` of the other projects' checkouts that `zui-guard-others` in the common git directory lists, one path to a line: on 2026-12-18 the Matrix client's cache reached 92 GB, the disk fell to 11 GB, and the cut under half the floor took the cache of focus-visible's landing, whose two bench-checks failed. `doctor.sh` of the `verify-zui` skill fails under 5 GB free. |
| A guard of the disk runs whenever an agent works while a lane is left to land. | The hook of `.claude/settings.json`, which before each Bash command of an agent in any checkout asks `.audit/swarm/guard.sh start` of the main checkout for a guard, once a minute at most; `start` starts one unless one runs or no lane is left. `.audit/swarm/test.sh` kills a guard and has the hook start another. Until 2026-12-13 only `overlap.py` and `land.sh` started the guard, and it died with each restart of the app that runs the agents: on 2026-12-12 the guards started at 02:04, 03:43 and 04:41 UTC each vanished with no line of their end in `zui-guard.log`, in the gap after the first the disk filled and stopped four lanes, and the rule to start one by hand before a resume stood only in the lander's notes. |
| Evidence lives in the repository, not in a scratch directory, a probe under `.audit/probes/` runs anywhere, and a recipe reads no fixed path under `.verify/`, which git ignores. | `lint/checks/no-scratch-paths.sh`. |
| Each recipe gives its own names to what it writes under `$RUN`, so that several recipes run into one evidence directory keep each one's evidence. | `lint/checks/recipe-names.sh`. |
| A recipe of the verification map states a test count as a floor, "at least N passed and none failed", and how many tests a break fails as "at least N failed", since a later lane's test may catch the break too. It quotes no exact count of instructions: it says what the count shows, such as the same count in five runs, and gives its size in prose with "about", since every lane that changes what the code costs moves the count, and `bench-check` guards the cost. A size that the compiler checks, such as `box_size`, is named by its constant. It gives no number of the benchmark's scenes and says "every scene", since each scene a lane adds makes the number stale. | `lint/checks/recipe-counts.sh`. Six commits on 2026-12-01 and 2026-12-02 did nothing but quote new counts of instructions or new sizes in recipes. When the gradients scene made 23 on 2026-12-08, about forty recipes still quoted `every one of 22 scenes`, and bench-check now prints no count of scenes. |
| Each step of a recipe gives its own commands, which run as written: no placeholder, no loop or copy in prose, no program another recipe must build first, a test run and a restore for each edit of the source, and `$RUN` never joined to `$PWD`, since `RUN` is absolute. | `lint/checks/recipe-steps.sh`. A break that edits more than one line is a patch in `.claude/skills/verify-zui/breaks/`. |
| A runner takes a recipe step's commands from `step.py` of the `verify-zui` skill, which prints or runs them as the step writes them, and never types one out; so every command in a recipe stands where `step.py` finds one, after "run" or "then", and a line of output never does. | `lint/checks/recipe-commands.sh`, which runs `step.py --check` and fails on a span that reads as a command where no command stands, on a command bash cannot parse, and on a command whose first word is no program. Typed out, a break's `until.\*` lost its backslash on 2026-12-02; on 2026-12-01 runners swapped the waits of five proofs, and one that guessed which spans were commands opened four windows on the owner's desktop. |
| A break never throws away a runner's own edits, though it puts its file back with `git checkout`, which drops every edit that is not staged. | `step.py --run` refuses a step that puts back a file with unstaged edits, and names the file. On 2026-12-03 a break of css-tree threw away lane generated-content's uncommitted changes to `src/css/tree.zig`, and the three breaks after it failed on a tree that no longer compiled. |
| A break proves its test only when that test fails: an exit code of 1 is also what a build that stopped gives, and what another test's failure gives. | `step.py --run` of the `verify-zui` skill, which reads what `capture.sh` kept of each command and exits 1, naming the command, when its exit code is not the one the step states, when a break that runs `zig build test` exited 1 with no test failed, and when the output lacks a line or a test that the step says it names. A break of a check the compiler makes passes when the step quotes the compiler's words. Six repairs between 2026-12-08 and 2026-12-11 fixed breaks that stopped the build, failed no test or failed another, each found by a reader: `step.py --run` printed each exit code and always exited 0. Run at the commit before the repair of 2026-12-11, it exits 1 on the static-position break of inline-layout and names the unused constant. |
| A break in a recipe edits the code as it is now, a patch it applies still applies, and what the edit leaves compiles, so that the break fails a test and not the build. | `lint/checks/recipe-edits.sh` runs each `sed` and `perl` edit of a recipe on a copy of its file, also inside `sh -c`, and fails when the copy comes out the same; it runs `git apply --check` on each patch; and it runs `zig ast-check` on each Zig file a break has edited, which refuses a parameter or a constant that the edit left unused and a name it left undeclared. Five repairs between 2026-12-08 and 2026-12-11 fixed ten breaks that left one unused, in the recipes motion-departures, text-wrap, text-limits, font-shorthand and inline-layout, and the check's first run found two more on master. An error that needs the types, which `ast-check` does not see, shows only when the break runs, and `step.py --run` then says so. |
| A picture taken after an input shows the window's reaction to it, not the window before it. | `compositor.sh settle` of the `verify-zui` skill, which after an input that `inject.py` counted waits for the picture to differ from the one it last saved before it looks for a still picture. On 2026-12-03 lane text-decoration's settle after a click returned in under a second with the picture from before the click, and its report said the click worked. |
| A proof command reaches no desktop display and no desktop session bus. | `capture.sh` of the `verify-zui` skill gives every command it runs outside a session of `compositor.sh` a Wayland display that no compositor serves, no X display, and a session bus address that no bus serves. `compositor.sh` gives its clients a runtime directory of their own and no session bus address. A test run that sets a variable takes the environment Zig cached when the build was configured, so `setVariable` and `removeVariable` of `build/tests.zig` give it the same dead ones, and `lint/checks/run-env.sh` makes them the only way to set one. |
| Agents that work at the same time build once, not each for itself. The owner asked for it on 2026-12-23, when the release build of the benchmark, 17 minutes of one core, ran in four checkouts for changes of a few lines. | `.audit/swarm/round.py`, which merges the commits of every agent that waits onto master, builds that tree once, answers each, and splits a round that fails until it knows whose commit did it. `land.sh` asks it for the exact merged tree, and a check that passed on a tree is not run on it again. The hook of `.claude/settings.json` refuses `zig build bench-check` in an agent's own checkout, and `.audit/swarm/round-test.sh`, which `zig build lint` runs, tests the builder. |
| A landing passes the reference pages and builds every program on the merged tree, not only on each lane's own. | `land.sh`, which asks for `zig build reftest` and `zig build programs` beside the tests and the linters. The pages give the same pictures on a loaded machine as on an idle one, since neither side of their harness reads the wall clock between a page's input and its snapshot (`.audit/probes/reftest-clock/`). `programs` finds every executable a step installs, so a new program needs no list. On 2026-12-02 lane wayland-follow's draw asked the backend for a platform that the reference harness's backend has not, and the pages stopped compiling while every check that land.sh ran then passed (`c85c3af`); the same day lane paint-gaps made a shadow's blur `f16`, and `vulkan-demo` stopped compiling unseen until a proof of lane profiling built it. |
| No landing loses a CSS reference test of web-platform-tests that zui passed. The owner asked on 2026-12-10 that zui not regress on any specification. | `land.sh`, which runs `zig build wpt -Dwpt-quick`: it runs every test that `tests/wpt/passes.txt` records and fails naming each one that no longer passes. A lane that makes a test pass records it with `zig build wpt -Dwpt-gains`. A line leaves the record only by the owner's word, and goes to `tests/wpt/waiting.txt` under what it waits for; `lint/checks/wpt-waiting.sh` fails a test there that has no reason or that passes again. On 2026-12-10 the `font` shorthand lost fourteen tests that had passed only because zui ignored `font`, and the owner parked them there. |
| A probe times the stages of today's code with marks of `zui.trace` in the source, which `-Dtrace-marks` prints, and not with a patch of prints, which stops applying whenever its files move. A patch for a fixed past commit stays, when a script of its probe checks that commit out first. | `lint/checks/probe-patches.sh`, which refuses a patch under `.audit/probes/` or `.claude/skills/verify-zui/breaks/` that adds a `std.debug.print` line. On 2026-12-02 three lanes made start-up patches again because `src/app.zig` had moved under them. |
| A landing whose merge conflicted gets the same checks as any other: the lander resolves the files, stages them and runs `land.sh` again, and types no check out. | `.audit/swarm/land.sh`, which finds the merge of its branch in progress, refuses one with changes that are not staged, and runs every check and `review.py` on it. It also merges `tests/wpt/passes.txt` as a set, every test of either side that neither took out, so that the record alone stops no landing. Until 2026-12-11 it sent the lander to run the checks by hand in a message that named four of the six, and the lander typed them out for wpt-crashes on 2026-12-10 and for inline-layout on 2026-12-11, whose one conflict was the 52 tests the owner had parked among the lines the lane added. Replayed on that merge, the script gives the pass record that the lander made by hand, byte for byte. |
| A lander sees each file a lane changed outside its fence and each scene whose baseline it raised, not only what its report says, and none of the lane's own new pages among them. | `.audit/swarm/review.py`, which `land.sh` runs after its checks, and which reads a `*` in a fence, as in `tests/reftest/<lane>-*/`, as any run of characters but a slash: read as a plain path, it put every new page of seven lanes of 2026-12-10 and 2026-12-11 in the list. On 2026-12-01 twelve lanes changed files outside their fences, and one raised one-cell's baseline by 1.66% in its own commits, which the check of the merged tree reads as allowed. |
| A record that `Ui.append` keeps beside an element only when a predicate of `style.Box` says so (`isTarget`, `hasDecor`, `hasRareLayout`, `isGrid`, `hasTransform`, `isPositioned`) is kept for every field its `init` reads, since a sheet may later need what the body declared. | The test "a field that changes a box's record is one whose predicate keeps the record" in `src/Tape.zig`, which changes each field of `Box` from its default and fails, naming the field, the record and the predicate, when the record changes and the predicate leaves it out. On 2026-12-02 a cell whose display a sheet set lost the spans its body declared, since `isFlexbox` named no span, and the test then found six more such fields. |
| A struct that every element pays for, `style.Box` and the cascade's `Style`, keeps a group that most elements leave unset out of line, and so does the cascade's `Value`, which every declaration carries; each changes size only in a commit that sets its recorded size and says why. | A compile-time check beside each, `box_size` in `src/style.zig`, and `style_size` and `value_size` in `src/css/cascade/Style.zig`, whose errors name the design in `docs/research/css-engine.md` or the rule that a feature costs nothing where it is not used, and `review.py`, which lists a change of any of them to the lander. Seven lanes grew `Box` inline to 888 bytes on 2026-12-01 and 2026-12-02, some under the benchmark's tolerance of 0.1% and some with a raise of the baseline. On 2026-12-09 lane property-wiring put the `calc-size()` mark in the value of every width and height, which every sheet then paid for (`.audit/probes/pay-for-use/`). |
| A header in front of a value whose type its holder cannot name, such as `view.Header`, names the type by `type_tag.of(T)` of `src/type_tag.zig`, never by a function pointer, since a release build folds into one the functions whose code is the same. | `lint/checks/no-function-identity.sh`, which refuses a comparison with a function's address, and the test of `src/type_tag.zig`, which `zig build test` also runs in the fast mode. `view.Instance(V).owns` named a view's type by `header.freeFn == &free` and `element_state.Instance(T).owns` copied it; under `-Doptimize=fast` on 2026-12-08 the inspector's tests took a view of one type for a view of another while every debug test passed. |
| An agent stops and finds only the processes of its own checkout, by their ids, and never by a name or a pattern, since every lane and the lander run the same commands. | The hook of `.claude/settings.json`, which runs `.audit/swarm/own.py hook` before each Bash command of an agent and refuses `pkill` and `killall`, a `kill` of what `pgrep` found by a pattern, and a `kill` of a process that works in another checkout; its message names `own.py`, which lists the processes of a checkout and stops one of them. `lint/checks/no-pattern-kill.sh` refuses the same in a script or a recipe, where the hook sees only the script's name, and `.audit/swarm/test.sh`, which `zig build lint` runs, tests both. On 2026-12-12 lane text-select ran `pkill -f` on the command line of `zig build test`, which ended the test step of the landing of lane text-area, and the rule that followed stood only in `.audit/swarm/RULES.md`. |
| No AI attribution line in a commit, and no private word in a commit, a branch or a tag. | `.githooks/commit-msg` and `.githooks/pre-push`. `.githooks/post-checkout` deletes a leftover branch by itself. |

| Rule | Why nothing can check it |
|---|---|
| Study std before a write, and name the std file you followed. | Only a reader can tell a model from a guess. |
| Take a library from the owner's forge before writing its job by hand. | No check knows that a library exists. |
| A C library built by Zig and its Zig bindings live in two repositories of the forge: `gro/<name>` is the build, which holds no bindings, and `gro/zig-<name>` is the bindings, which fetch the build. A project that needs the library only under something else then fetches the build alone. | The repositories lie outside this one, so no check here reads them. On 2026-12-10 the brief of lane ffmpeg put the bindings into `gro/ffmpeg` beside the build, and the owner split them into `gro/ffmpeg` and `gro/zig-ffmpeg`. |
| Work follows what changed. | Tests read the frame counters for the cases someone thought of. A new path that runs app code needs a new test. |
| A report of zui's readiness counts no gap for Zig itself: not that Zig is before 1.0, and not that zui follows master. | Only a reader can tell a gap of zui's from one of its language. On 2026-12-02 an answer to how close zui is to gpui listed Zig's maturity among the gaps, and the owner said Zig will reach 1.0 and be stable, so it does not count. |
| Speed means how a built zui program runs, never how long it takes to compile. | The tools time only built programs, but what a lane chooses to measure and optimize is a judgment. On 2026-12-02 the owner saw lane speed-reclaim weigh build times and said that only how the program runs counts. |
| An answer that says what zui draws, has or lacks rests on the file that shows it, read for that answer, and names the file. | No check reads an answer. On 2026-12-11 the lander told the owner, who was weighing an SVG library on it, that zui's scene draws paths on the GPU and that a resize would redraw one with no rasterizing, and sized a CPU renderer as new to zui. `scene.Record.Kind` has no path, `src/path/element.zig` rasterizes one through FreeType into the glyph atlas at each size, and `src/software/` draws a frame on the CPU. The lander found it three answers later, on reading the scene to size the work. |
| A number in a report needs its evidence. | Instruction counts are checked, but a timing claim is run only when someone runs it, and a loaded machine makes a threshold on time lie. A lane reported its cost on one scene while it slowed another by 5.8%, which the speed guard found. |
| A window proof runs inside the isolated compositor, never on the owner's desktop. | `capture.sh` keeps what it runs off the desktop, but nothing checks a program started without it. A runner that took a path in a recipe for a command opened four windows on the owner's desktop on 2026-12-01. |
| A commit message says why, in whole sentences. | The owner's own commit hook checks style, outside this repository. |
| Before a lane is launched, `python3 -I .audit/swarm/overlap.py` on its brief lists the lanes that have not landed and share its files, and their briefs are read first. The script reads a brief's fence from the first paragraph or list under its "## Yours", so that part names only the lane's own files. | Launching happens in the parent's session, outside git, so nothing can refuse it. Lane clipboard was launched on 2026-12-01 while lane platform-text, which had the clipboard in its brief, was still running, and duplicated it. |
| A lane of a swarm lands through `.audit/swarm/land.sh`: a merge, never a cherry-pick. | Nothing can tell a cherry-picked commit from another. The script is the supported way, and it will not start while a cherry-pick or the merge of another branch is half done. |
| A lane whose change alters what a recipe prints updates that recipe, whichever lane wrote it. | `lint/checks/recipe-edits.sh` catches a break whose edit stopped applying, but a number, a pixel or a line that a recipe expects shows only when someone runs the recipe, and the recipes that need a GPU or a window do not run in `zig build lint`. On 2026-12-02 lane cascade-finish gave `style.Box` the field `attached`, cleared it in its own test, and left the two probes that compare a class's box with one written out, so the "A constant" steps of the CSS, CSS map and classes recipes failed until a later pass ran them. |
| A finding a later reader needs, such as a fault report or a probe of a bug, goes under `.audit/probes/<lane>/` and is committed. | Nothing can tell a finding from a run's transcript under `.verify/`. |
| Check a lane's numbers and file names against its evidence before it lands. | A report is a message, not a file, so no check can read it. Three reports stated something false: a file list, a count of parts, a directory said to be gone. The lane rules now ask that a claim of absence or failure quote the command that showed it. |
