// The grid scene of bench/scenes.md in plain DOM, the way a competent web
// developer writes it for speed: the elements are made once, and a frame
// changes the background of the cells whose version changed and nothing
// else. The browser then restyles and repaints what changed.
//
// grid.html?size=small|large&variant=rebuild|one-cell|text|scroll&style=styled|plain&frames=N&warmup=N[&mode=startup][&state=rust]
//
// With state=rust, which runs in Tauri only, the state lives in Tauri's Rust
// side and crosses its IPC every frame.
"use strict";

(async () => {
    const sizes = {
        small: { rows: 50, cells: 20, cell_h: 12, row_pad: 2, gap: 2, fixed_w: 48, root_pad: 8 },
        large: { rows: 100, cells: 100, cell_h: 6, row_pad: 1, gap: 2, fixed_w: 8, root_pad: 8 },
    };
    const size = bench.param("size", "small");
    const variant = bench.param("variant", "rebuild");
    const style = bench.param("style", "styled");
    const grid = sizes[size] ?? bench.fail(`no grid size ${size}`);
    if (!["rebuild", "one-cell", "text", "scroll"].includes(variant)) bench.fail(`no variant ${variant}`);
    if (!["styled", "plain"].includes(style)) bench.fail(`no style ${style}`);
    // bench/scenes.md defines text for the small grid only.
    if (variant === "text" && size !== "small") bench.fail("text runs on the small grid only");
    const frames = bench.count("frames", 300);
    const warmup = bench.count("warmup", 30);
    const styled = style === "styled";

    const versions = new Uint32Array(grid.rows * grid.cells);
    const color = (row, index) => (row * 31 + index * 17 + versions[row * grid.cells + index]) & 0xffffff;

    // The root fills the window. In `scroll` it holds a scroll container of
    // 540 pixels, which takes the root's padding and holds the rows.
    const root = document.getElementById("scene");
    bench.fit(root);
    let column = root;
    if (variant === "scroll") {
        column = document.createElement("div");
        column.className = "scroller";
        root.append(column);
    } else {
        root.classList.add("column");
    }
    column.style.padding = `${grid.root_pad}px`;
    column.style.gap = `${grid.gap}px`;

    const cells = [];
    for (let row = 0; row < grid.rows; row++) {
        const line = document.createElement("div");
        line.className = styled ? "row styled" : "row";
        line.style.padding = `${grid.row_pad}px`;
        line.style.gap = `${grid.gap}px`;
        for (let index = 0; index < grid.cells; index++) {
            const cell = document.createElement("div");
            cell.className = (index % 2 === 0 ? "cell share" : "cell fixed") + (styled ? " styled" : "");
            cell.style.height = `${grid.cell_h}px`;
            if (index % 2 === 1) cell.style.width = `${grid.fixed_w}px`;
            cell.style.backgroundColor = bench.hex(color(row, index));
            if (variant === "text") {
                cell.classList.add("label");
                cell.textContent = `r${row}c${index}`;
            }
            line.append(cell);
            cells.push(cell);
        }
        column.append(line);
    }

    const firstFrame = await bench.afterFrame();
    const scene = { scene: "grid", size, variant, style };
    if (bench.param("mode", "run") === "startup") return bench.ready(scene, firstFrame);

    // The scroll container's offset. The app keeps it so that a frame
    // never reads layout back.
    let offset = 0;
    const limit = column.scrollHeight - column.clientHeight;
    const contentHeights = { small: 914, large: 1014 };
    if (variant === "scroll" && column.scrollHeight !== contentHeights[size]) {
        bench.fail(`the scroll container's content is ${column.scrollHeight} pixels high, not ${contentHeights[size]}`);
    }

    const steps = {
        rebuild(frame) {
            versions.fill(frame);
            for (let row = 0, i = 0; row < grid.rows; row++) {
                for (let index = 0; index < grid.cells; index++, i++) cells[i].style.backgroundColor = bench.hex(color(row, index));
            }
        },
        "one-cell"(frame) {
            const i = frame % (grid.rows * grid.cells);
            versions[i] += 1;
            cells[i].style.backgroundColor = bench.hex(color(Math.floor(i / grid.cells), i % grid.cells));
        },
        scroll() {
            offset = offset + 3 > limit ? 0 : offset + 3;
            column.scrollTop = offset;
        },
    };
    steps.text = steps.rebuild;

    // With `state=rust`, Tauri's Rust side keeps the versions and the
    // offset, and each frame puts in the DOM what Rust says changed.
    const applies = {
        rebuild(buffer) {
            const words = new Uint32Array(buffer);
            for (let i = 0; i < words.length; i++) cells[i].style.backgroundColor = bench.hex(words[i]);
        },
        "one-cell"(buffer) {
            const [i, value] = new Uint32Array(buffer);
            cells[i].style.backgroundColor = bench.hex(value);
        },
        scroll(buffer) {
            offset = new Uint32Array(buffer)[0];
            column.scrollTop = offset;
        },
    };
    applies.text = applies.rebuild;

    let samples;
    let ipc = {};
    if (bench.isRust) {
        await bench.invoke("grid_init", { rows: grid.rows, cells: grid.cells, limit });
        const noop = await bench.ipcRoundTripNs(200);
        const run = await bench.runIpcFrames(frames, warmup, (frame) => bench.invoke("grid_advance", { variant, frame }), applies[variant]);
        samples = run;
        ipc = {
            state: "rust",
            ipc_mean_ns: bench.stats(run.ipc).mean_ns,
            render_mean_ns: bench.stats(run.render).mean_ns,
            ipc_noop_mean_ns: noop,
        };
        // The page checks the colors against the state Rust holds.
        versions.set(new Uint32Array(await bench.invoke("grid_versions")));
    } else {
        samples = (await bench.runFrames(frames, warmup, steps[variant])).get("all");
    }

    // Checked once the frames are done, so it costs none of them.
    let colorsMatch = true;
    const rows = column.children;
    for (let row = 0; row < grid.rows; row++) {
        if (getComputedStyle(rows[row]).backgroundColor !== "rgb(32, 32, 32)") colorsMatch = false;
        for (let index = 0; index < grid.cells; index++) {
            const cell = cells[row * grid.cells + index];
            if (getComputedStyle(cell).backgroundColor !== bench.rgb(color(row, index))) colorsMatch = false;
            if (variant === "text" && cell.textContent !== `r${row}c${index}`) colorsMatch = false;
        }
    }
    if (variant === "scroll" && column.scrollTop !== offset) bench.fail(`the container is at ${column.scrollTop}, not ${offset}`);

    bench.done(
        {
            ...scene,
            frames,
            warmup,
            ...bench.stats(samples.frame),
            ...(bench.isRust ? ipc : bench.parts(samples)),
            ...bench.countRects(root),
            colors_match: colorsMatch,
            rows_rendered_per_frame: variant === "one-cell" ? 1 : null,
            offset: variant === "scroll" ? offset : null,
        },
        firstFrame,
    );
})();
