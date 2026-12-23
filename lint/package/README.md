# zui as a fetched package

A project that depends on zui by URL gets only the files that `.paths` of
`build.zig.zon` names. Every test of the repository runs inside the
repository, where every file is there, so none of them sees a build that
reads a file outside those paths.

`run.sh` archives the repository's index, fetches the archive into a copy of
`consumer/` with `zig fetch --save=zui`, builds it, and runs it. The program
prints the size of one of zui's icons, so it needs the core module, its
libraries, and the icons that the build makes from `assets/icons/`.
`lint/checks/package.sh` runs it in `zig build lint`.

## What it found

zui's build once read `assets/icons/` while it configured, and `assets`
was not in `.paths`. With Zig `0.18.0-dev.1375+c37d733de` on 2026-12-01,
the probe failed with

```
panic: unable to open the icon directory assets/icons: FileNotFound
```

With `assets` added to `.paths`, it prints `check icon is 24 by 24` and
exits 0. It takes about 23 seconds after zui changes and 4 when nothing
changed.
