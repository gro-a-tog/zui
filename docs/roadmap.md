# Roadmap

zui is built in phases. Each phase ends in a check that someone can run. A
phase is done when its check passes, not when its code exists.
`docs/design.md` has the shape these phases build.

| Phase | What it adds | Done when |
|---|---|---|
| 0. Scaffold | The package, the test step, the linters, the verification skill. | `zig build test` and `zig build lint` pass, and the lint canary fails as it should. Done. |
| 1. Core | The tape, `Ui`, views and `mount`, layout, paint into the scene, and the testing backend. No window. | The tests pass. The benchmark builds the `rebuild` and `one-cell` scenes of `bench/scenes.md` in zui and in gpui, and zui's median frame time is at or below gpui's on both, over at least five interleaved runs. |
| 2. Pixels | A Wayland platform and a Vulkan renderer that draws the scene: rectangles, borders, rounded corners. | An example window runs in the isolated compositor of the `verify-zui` skill, and its screenshot shows the declared rectangles. The feature map gains its first window. |
| 3. Text | A text stack behind the seam, the line cache, the glyph atlas, wrapping. | A screenshot shows shaped, wrapped text. The benchmark's `text` variant runs on both sides. |
| 4. Input | Pointer and keyboard, focus, clicks, hover and pressed looks, the keymap. | The counter example is driven through virtual input in the isolated compositor, and the screenshot shows the new count. |
| 5. Scrolling | Scroll containers and the virtual list. | A 100,000-row table scrolls, and a scroll inside the overscan margin runs no app code. A scrolling scene joins the benchmark. |
| 6. Editing | Text fields, selection, input methods, the clipboard. | The todo example's test passes headless and its window accepts typed and composed text. |
| 7. Looks | Shadows, anchored overlays, transitions, images, vector paths. | The popover and the animated panel of the design's call sites run, each with a screenshot. |
| 8. Reach | Work on other threads through `std.Io`, several windows, accessibility. | A background task updates a view, two windows run at once, and a screen reader names a button. |
| 9. Platforms | X11, macOS, Windows. | The counter example runs on each. |

## Decisions that wait for the owner

Each of these is a dependency. The first build takes the choice that a probe had already proven on the development machine, so that zui runs, and keeps each one behind a directory that can be replaced. None of them is settled until the owner says so.

| Phase | Decision | What is known |
|---|---|---|
| 2 | Link `libwayland-client`, `libvulkan`, and `libxkbcommon` from the system, with bindings from `b.addTranslateC` over their headers. | Taken for the first build. A probe did this on the development machine and created a presentable Vulkan surface. Vulkan's Wayland surface needs `libwayland-client`. The alternatives are the owner's `zig-wayland` fork, which needs a two-word fix first, and hand-written Vulkan bindings. `docs/research/platform-options.md` has them all. |
| 2 | Shaders written in GLSL and compiled with `glslc` at build time, or written in Zig for the SPIR-V backend. | GLSL is taken for the first build, and the same shader is being written in Zig beside it to compare. `glslc` adds a build tool. The Zig backend adds none, is younger, and needs inline SPIR-V to sample a texture. |
| 3 | The text stack: HarfBuzz, FreeType and Fontconfig from the system, or something written in Zig. | The three C libraries are taken for the first build. Nothing in Zig shapes text today. Line breaking is written in Zig in the core. |
