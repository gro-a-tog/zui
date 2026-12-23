# Lint

`zig build lint`, run from the repository root, builds
[zlinter](https://github.com/gro-a-tog/zlinter) and runs it over zui
with the built-in rules that std follows and the project's own rules, which
live in `rules/`. It first runs the tests of the project's own rules.

| Command | What it does |
|---|---|
| `zig build lint` | Tests the project's rules, then runs the linter. |
| `cd lint && zig build test` | Tests the project's rules only. |
| `cd lint && zig build lint -- --rule this_alias` | Runs one rule. `--include <path>` lints a path of your choice in place of zui's files, and `--format json` prints JSON. |

## Why the linter is a package of its own

A dependency listed in zui's `build.zig.zon` has its `build` function
compiled into every `zig build`, in zui and in every project that depends on
zui. A linter whose build script lagged a newer Zig would then stop
`zig build` and `zig build test`. Here zui's `build.zig` only starts a child
`zig build` in this directory, so such a linter fails `zig build lint` and
nothing else. `build.zig.zon` pins it by commit.

## Answering a finding

Fix the code when the rule is right. When it is wrong for one line, say so
on the line above, with the reason after the dash:

    // zlinter-disable-next-line function_naming - returns `?type`, which is a value and not a type

## The project's rules

The first three come from tako's lint package, so that a fix to a rule can
travel between the two. `no_c_outside_ffi` differs in its messages alone:
tako's name the GTK helpers of its desktop client, and zui's name an FFI
directory. The others were rules of
[ziglint](https://github.com/baskingspot/ziglint), which `zig build lint`
ran beside zlinter, in our port to Zig master, until they moved here, so
that one linter reads each file once. Each file's tests include ziglint's
own tests of the rule.

| Rule | Was | Flags |
|---|---|---|
| `no_name_prefix` | | A function or container-level declaration whose first word is `zig` or `zui`. `extern` and `export` declarations keep their C names. |
| `no_c_outside_ffi` | | `@ptrCast`, `@alignCast`, `@constCast`, `anyopaque`, `[*c]T`, and `@import("c")`. A directory that holds bindings to C turns the rule off in its own `zlinter.zon`. |
| `no_unapproved_vtable` | | A struct declared as `VTable`, and a struct field named `vtable`. An approved interface carries the disable comment with its reason. |
| `no_duplicate_import` | Z007 | A declaration whose value is an `@import` of a path that an earlier declaration of the file imports. |
| `split_compound_assert` | Z016 | `assert(a and b)` with std's assert, as `std.safety.assert`, as `std.debug.assert`, or by a name the file gives either. ziglint knew only `std.debug.assert`, which std has since renamed, so it passed four such asserts in zui. |
| `this_alias` | Z019, Z021, Z022 | `const X = @This();` in a struct that has a name; at the top of a file with fields, an alias that is neither the file's name nor `Self`; and in a struct with no name, an alias that is not `Self`. |
| `no_redundant_catch` | Z025 | `x catch \|err\| return err`, which is `try x`. |
| `prefer_write_all` | Z034 | `print` of a format with no placeholders and no arguments on a `std.Io.Writer`, which is `writeAll`. |
| `specific_testing_assertion` | Z036 | `std.testing.expect` of `std.mem.eql`, `startsWith` or `endsWith`, of `std.meta.eql`, or of `std.math.approxEqAbs` or `approxEqRel`, which std's testing has an assertion for that prints what differs. |
| `no_instance_decl_access` | Z027 | A constant, or a function that takes no value of its type first, reached through a value of the type. Zig master refuses both itself, with "no field named" and "no field or member function named", so the rule finds only code that no build analyses. |

ziglint's Z003, Z005, Z009 and Z014 have a built-in rule of zlinter that
does the same: a file that does not parse is zlinter's `syntax_error`, a
function that returns a type is `function_naming`'s, a file with fields is
`file_naming`'s, and an error set is `declaration_naming`'s.

We set each of these rules beside ziglint, built at the commit zui last
pinned, on std and on a case of each rule. On the std of Zig
`0.18.0-dev.1829+2d368e17e`, all 557 files, both find the same places for
every rule but one: Z005 and `function_naming` 3, Z007 and
`no_duplicate_import` 1, Z019, Z021 and Z022 and `this_alias` 41, Z025 and
`no_redundant_catch` 2, Z034 and `prefer_write_all` 3, Z036 and
`specific_testing_assertion` 14, and Z003, Z009, Z014 and Z027 none.
`split_compound_assert` finds ziglint's 20 and 13 more, each a real
`assert(a and b)`: under `comptime`, in a method of a struct that a generic
function returns, and in a prong of a switch, where ziglint's walk of the
tree did not reach. On the cases, both find each case. On zui, ziglint
found nothing, and the new rules found the four compound asserts, which
zui has since split.

## Which rules are on

A built-in rule is on when std itself follows it. Where the places a rule
applies to can be counted, std breaks it in under 5% of them. Where they
cannot, std breaks it less than once in 10,000 lines. A rule whose limit is
a free number stays off, because any limit can be tuned until std passes.

## ziglint's rules, and the evidence

This is the evidence that chose which of ziglint's rules zui kept, and so
which moved into `rules/`. Each rule ran over the std of Zig
`0.18.0-dev.1279+81de6a1c6`, without the directories that copy a foreign
format (`c`, `os`, `posix`, `Target`, the ELF, Mach-O, COFF, DWARF, PDB,
Wasm and SPIR-V files, `valgrind`, `zig/llvm`, `zig/system`,
`zig/c_translation`): 397 files, 327,883 lines, so the bar is 33 findings.
Where ziglint and zlinter checked the same thing, zlinter's rule ran and
ziglint's was off: naming (Z001, Z006), unused declarations (Z013) and
deprecated names (Z011).

### Kept

| Rule | Findings in std | Now |
|---|---|---|
| Z003 Parse error | 0 | `syntax_error` |
| Z005 Type function names should be PascalCase | 3 | `function_naming` |
| Z007 Duplicate import | 2 | `no_duplicate_import` |
| Z009 Files with top-level fields should be PascalCase | 0 | `file_naming` |
| Z014 Error set names should be PascalCase | 0 | `declaration_naming` |
| Z016 Split compound assert | 22 | `split_compound_assert` |
| Z019 `@This()` in named struct | 13 | `this_alias` |
| Z021 File-struct `@This()` alias | 8 | `this_alias` |
| Z022 `@This()` alias in anonymous struct should be Self | 19 | `this_alias` |
| Z025 Redundant catch returning error | 2 | `no_redundant_catch` |
| Z027 Access declaration through type instead of instance | 0 | `no_instance_decl_access` |
| Z034 Use writeAll for literal prints on Io.Writer | 3 | `prefer_write_all` |
| Z036 Use specific std.testing assertions | 28 | `specific_testing_assertion` |

### Left out

| Rule | Findings in std |
|---|---|
| Z024 Line exceeds maximum length | 3,524, and its limit is a free number |
| Z035 Use alias instead of qualified path | 1,484 |
| Z006 Variable names should be snake_case | 624 (zlinter's `declaration_naming` instead) |
| Z032 Acronyms should use standard casing | 500 |
| Z020 Inline `@This()` | 459 |
| Z015 Public function exposes private error set | 303 |
| Z010 Prefer anonymous init when type is known | 200 |
| Z004 Prefer anonymous struct init with type annotation | 179 |
| Z001 Function names should be camelCase | 146 (zlinter's `function_naming` instead) |
| Z028 Inline import | 133 |
| Z026 Empty catch block suppresses errors | 109 |
| Z011 Deprecated function call | 109 (zlinter's `no_deprecated` instead) |
| Z017 Try in return | 76 |
| Z029 Redundant `@as` in call argument | 75 |
| Z023 Parameter order convention | 60 |
| Z031 Avoid underscore prefix in identifiers | 59 |
| Z002 Named discard | 55 |
| Z030 deinit should set `self.* = undefined` | 39 |
| Z012 Public function exposes private type | 35 |
| Z018 Redundant `@as` cast | 35 |
| Z013 Unused import | 24 (zlinter's `no_unused` instead) |
| Z033 Avoid redundant words in type names | off by default |

## zlinter's built-in rules, and the evidence

A built-in rule is on when std itself follows it. Each one ran over the std
of Zig `0.18.0-dev.1272+2ff397f75`: 571 files, 467,323 lines. Names in
`c`, `os`, `posix`, `Target`, the ELF, Mach-O, COFF, DWARF, PDB, Wasm and
SPIR-V files, `valgrind`, `zig/llvm`, `zig/system` and `zig/c_translation`
copy a foreign format, so the counts below use the other 393 files (313,941
lines) unless they say "all std".

The test is this. Where the places a rule applies to can be counted, std
breaks it in under 5% of them. Where they cannot, std breaks it less than
once in 10,000 lines. A rule whose limit is a free number stays off, because
any limit can be tuned until std passes.

### On

| Rule | What std does |
|---|---|
| `declaration_naming` | 902 of 46,600 declarations break the style (1.9%). The length limits are off: 5,555 names are shorter than three characters. The check on a namespace's name is off too. The rule takes every struct with no fields for a namespace, and in zui such a struct is as often a type: a view with no state, empty props or options, a hash context. std names those in TitleCase, as `std.hash_map.StringContext`. With the check on, the first five lanes wrote ten disable comments for 21 such types in one evening. |
| `field_naming` | 594 of 16,069 fields break the style (3.7%), 505 of them enum fields in 19 files. A field that holds a type is snake_case, as in `child: type`: std has 22 of those and 4 in TitleCase. The length limits are off. |
| `function_naming` | 154 of 9,956 functions (1.5%) and 86 of 21,844 parameters (0.4%). |
| `file_naming` | 1 of 393 files. |
| `require_fmt` | No file fails `zig fmt`. |
| `switch_case_ordering` | 82 of 3,685 `else` prongs in all std are not last (2.2%). |
| `no_orelse_unreachable` | 4 uses, against 1,404 of `.?`. |
| `no_hidden_allocations` | 3 findings, in one file. |
| `no_comment_out_code` | 15 findings. |
| `no_literal_only_bool_expression` | 18 findings in 5 files. |
| `no_unused` | 204 of 3,835 private container-level declarations are unused (5.3%). On by judgment: the 16 checked by hand are all dead code, and the compiler already rejects an unused local. |
| `no_deprecated` | 548 references in 83 files, half of them three renames std has not finished, such as `std.builtin` to `std.lang`. On by judgment: each finding quotes std's own instruction, and AGENTS.md already requires the new names. |

### Off

| Rule | What std does |
|---|---|
| `require_doc_comment` | 2,910 of 6,191 public functions have no doc comment (47%), and 2,734 of 3,748 other public declarations (73%). |
| `no_redundant_comptime` | 717 of 779 `type` parameters are written `comptime T: type` (92%). |
| `no_inferred_error_unions` | 389 of 2,022 public functions that return an error infer the set (19%). |
| `no_swallow_error` | 247 `catch unreachable` and 112 empty `catch` among 1,622 `catch` expressions. |
| `field_ordering` | 417 findings in 112 files. std does not sort fields. |
| `import_ordering` | 81 findings in 73 files. std does not sort imports. |
| `require_braces` | 565 findings in 84 files. |
| `require_exhaustive_enum_switch` | 248 findings in 33 files. |
| `no_literal_args` | 336 findings in 61 files. |
| `no_panic` | 315 findings in 35 files. |
| `no_todo` | 185 findings in 62 files. |
| `require_labeled_continue` | 84 findings in 29 files. |
| `no_empty_block` | 76 findings in 24 files. std writes `{}` as the void value and as an empty branch. |
| `no_global_vars` | All 52 container-level `var` declarations. |
| `no_unsafe_undefined` | 7,426 findings, 7,365 of them scalars and buffers. |
| `max_positional_args` | A free number. 221 functions in 72 files take more than five parameters. |
| `require_errdefer_dealloc` | 23 findings in 14 files, under the line. Off because upstream marks the rule experimental, and it misreads an arena-backed list in `zig/PkgConfig.zig`. |
| `build_zig_zon` | std has no `build.zig.zon` to test it against. |

## Checks on the repository

`zig build lint` also runs checks that no linter makes. Each is a script, and each exists because the same mistake happened more than once. `build/checks.zig` wires them in.

| Check | What it refuses | Why it exists |
|---|---|---|
| `lint/checks/no-scratch-paths.sh` | A tracked file that names a path in an agent session's scratch directory. | Two documents cited probes in a scratch directory as their evidence, and a restart would have emptied it. |
| `lint/checks/package.sh` | A project that fetches zui and cannot build it, because zui's build reads a file that `.paths` of `build.zig.zon` leaves out. It builds such a project from an archive of the index with the project in `lint/package/`, in about 23 seconds after zui changes and 4 when nothing changed. | The icons lane read `assets/icons/` while the build configured, and `assets` was not in `.paths`, so every project that fetched zui would have panicked. No test saw it, because every test runs inside the repository, where every file is there. |
| `lint/checks/test-runs.sh` | A build file that runs a test binary with `b.addRunArtifact` in place of `run` in `build/tests.zig`, which runs it each time. | A test run from the cache prints `cached` where its count would be, so sixteen proofs pointed the build at an empty cache to read a count and rebuilt every library each time. |
| `lint/checks/run-env.sh` | A build file that sets or drops an environment variable of a run step with `std.Build.Step.Run`'s own methods, in place of `setVariable` and `removeVariable` of `build/tests.zig`. | A run that sets a variable takes its whole environment from the one Zig caches when the build is first configured. A `zig build --help` on the maintainer's desktop configured a worktree, and the keyboard tests then ran with the desktop's Wayland display, X display and session bus, though the script that ran them had given them dead ones. The helpers give such a run a display and a session bus that nothing serves. |
| `lint/checks/no-rust.sh` | A Rust source, a cargo manifest or lock file, or a toolchain file outside `bench/`, and a line of `build.zig`, `build.zig.zon` or a file under `build/` that runs cargo or rustc or fetches a crate. Rust lives only as a rival that zui is measured against, as gpui and Tauri are under `bench/`. | The maintainer takes no Rust software into zui or its app (`docs/roadmap.md`). The rule lived only among the maintainer's decisions, and agents offered Rust twice: on 2026-12-01 the accessibility research offered AccessKit, built from Rust, and on 2026-12-02 an agent offered vodozemac for the Matrix client's encryption. The maintainer chose Zig both times. A vodozemac crate planted under `src/` and a build file that runs cargo each fail the check. |
| `lint/checks/no-meniscus-in-code.sh` | A line of a file under `src/` or `build/`, or of `build.zig`, that names Meniscus: a type, a constant, a preset, a branch or a comment. A reference page under `tests/reftest/` may name it. | The maintainer said on 2026-12-02 that Meniscus, the design language of the Matrix client, is a product of the CSS engine and must be general enough for any program to use (`docs/roadmap.md`). Five lanes running then built CSS features that Meniscus needs, and code that names it is where a special case would show. A planted `meniscus_spring` preset under `src/motion/` fails the check. |
| `lint/checks/no-function-identity.sh` | A line of Zig under `src/`, `build/`, `bench/`, `examples/` or `tests/`, or of `build.zig`, that compares a function's address: `== &free` for a function the file declares, or a field whose name ends in `Fn` on either side of `==` or `!=`. A header names its type by `type_tag.of(T)` of `src/type_tag.zig`. | A release build folds into one the functions whose code is the same, such as the `free` of two types of one size. `view.Instance(V).owns` named a view's type by `header.freeFn == &free`, `element_state.Instance(T).owns` copied it, and under `-Doptimize=fast` the inspector's tests took a view of one type for a view of another, while every debug test passed. |
| `lint/checks/wpt-waiting.sh` | A test that `tests/wpt/waiting.txt` lists and `tests/wpt/passes.txt` records too, and a test of the waiting list that stands under no `#` line. The list holds the tests the maintainer let go of the record, each under the feature it waits for or the section of a specification it contradicts. | `zig build wpt` fails a tree that loses a recorded test, so a line leaves the record only by the maintainer's word, and the reason has to outlive the conversation it was given in. On 2026-12-10 the `font` shorthand lost fourteen tests that had passed only because zui ignored `font` and so drew each test and its reference alike: eleven wait for six features and three contradict their specifications. A test that passes again is recorded by `-Dwpt-gains`, which takes its line out of the list, and the check fails when a merge brings the line back. A recorded test added to the list, and a test added under no comment, each fail the check. |
| `zig build bench-check`, which runs apart from `zig build lint` | A tree in which a scene of the benchmark costs more instructions per frame than `bench/baseline.zon` allows, by more than 0.1%. `zig build bench-check -Dupdate` records a cost that a commit means. | A dozen lanes added CSS to the frame path, and the rule that such a change runs the benchmark before and after had nothing behind it. Time moves with the load of the machine, so a threshold on it would lie, and a count of instructions does not move. |

A check that fails names the file to change.
