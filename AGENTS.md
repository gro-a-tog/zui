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

- `@cImport` is gone. Translate headers in the build with `b.addTranslateC`.
- `std.builtin` is `std.lang`, and optimize modes are `.debug`, `.safe`,
  `.fast` and `.small`.
- `packed` is `bitpack`. A `bitpack struct` needs an explicit backing
  integer to sit in an `extern struct`.
- `**` is gone. Use a typed `@splat`.
- `@intFromEnum` is `@backingInt`, and `@enumFromInt(i)` is
  `@fromBackingInt(@intCast(i))`.
- Mixed operators need parentheses: `(x & mask) + 1`, `(a or b) and c`.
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

## Speed is the point

zui exists to build a frame faster than gpui. Three rules keep it so.

- **Work follows what changed.** A view's body runs only when its props
  hash changes or an event, wake or timer targets it or a descendant. Hover,
  pressed and focus looks, scrolling, and transitions run no app code.
  `docs/design.md` states the rule in full. Keep it true.
- **A steady frame allocates nothing.** Per-frame lists keep their capacity.
  The guard is a test that wraps the allocator in
  `std.testing.FailingAllocator` and compares its counts across a warm frame.
- **A number needs its evidence.** A change on the frame path, which is
  declare, lay out, paint and compose, runs the benchmark in `bench/` before
  and after. Report the median, the range, the number of runs, and what
  limits the result. One run is a ballpark, and say so.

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

Run `zig build test` and `zig build lint`. `lint/README.md` explains each
rule and why it is on or off.

## Commits

Write the subject in the imperative and the body as whole sentences in
active voice, saying why. Leave out AI attribution lines. The branch is
`master`.
