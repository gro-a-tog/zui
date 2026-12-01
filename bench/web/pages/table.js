// The table scene of bench/scenes.md in plain DOM: a virtual list, the way
// a competent web developer writes one. The list's content is as tall as
// every row, and only the rows near what shows exist, each placed where the
// whole list would put it.
//
// The list keeps the rows that show, one more on each side, and `overscan`
// more, as zui's side does, so both sides build the same rows. A scroll
// that leaves fewer than one row past either edge declares the rows around
// where it stopped, and reuses the elements of the rows that left. Any
// other scroll changes nothing but the offset. The two kinds of frame cost
// different amounts, so the page reports each kind apart, as `inside` and
// `past`, as zui's side does.
//
// table.html?frames=N&warmup=N[&mode=startup]
"use strict";

(async () => {
    const rows = 100000;
    const cells = 5;
    const rowHeight = 24;
    const height = 1080;
    const overscan = 8;
    const step = 40;
    const limit = rows * rowHeight - height;
    const frames = bench.count("frames", 300);
    const warmup = bench.count("warmup", 30);

    const root = document.getElementById("scene");
    bench.fit(root);
    const list = document.createElement("div");
    list.className = "list";
    const content = document.createElement("div");
    content.className = "content";
    content.style.height = `${rows * rowHeight}px`;
    list.append(content);
    root.append(list);

    // The rows that exist, by index, and the elements of rows that left.
    const live = new Map();
    const spare = [];
    let first = 0;
    let end = 0;

    function makeRow() {
        const row = document.createElement("div");
        for (let index = 0; index < cells; index++) row.append(document.createElement("div"));
        for (const cell of row.children) cell.className = "cell";
        return row;
    }

    function fillRow(element, r) {
        element.className = r % 2 === 0 ? "row" : "row odd";
        element.style.top = `${r * rowHeight}px`;
        const children = element.children;
        for (let index = 0; index < cells; index++) children[index].style.backgroundColor = bench.hex(r * 31 + index * 17);
    }

    // The rows that reach into the window at `offset`.
    const showing = (offset) => [Math.floor(offset / rowHeight), Math.min(rows, Math.ceil((offset + height) / rowHeight))];

    // Declares the rows around `offset` when the margin runs out, and says
    // which kind of frame that made.
    function declare(offset) {
        const [top, bottom] = showing(offset);
        if (end > first && top - 1 >= first && Math.min(rows, bottom + 1) <= end) return "inside";
        first = Math.max(0, top - 1 - overscan);
        end = Math.min(rows, bottom + 1 + overscan);
        for (const [r, element] of live) {
            if (r < first || r >= end) {
                live.delete(r);
                element.remove();
                spare.push(element);
            }
        }
        for (let r = first; r < end; r++) {
            if (live.has(r)) continue;
            const element = spare.pop() ?? makeRow();
            fillRow(element, r);
            content.append(element);
            live.set(r, element);
        }
        return "past";
    }

    // The offset the app keeps, so that a frame never reads layout back. A
    // scroll from anywhere else, such as the wheel, lands in the handler.
    let offset = 0;
    declare(offset);
    list.addEventListener("scroll", () => {
        if (list.scrollTop !== offset) {
            offset = list.scrollTop;
            declare(offset);
        }
    });

    const firstFrame = await bench.afterFrame();
    const scene = { scene: "table", rows, cells };
    if (bench.param("mode", "run") === "startup") return bench.ready(scene, firstFrame);

    // A turn of the wheel moves the list and the list declares its rows at
    // once, as its scroll handler would, so the change and its frame fall in
    // one sample.
    const kinds = await bench.runFrames(frames, warmup, () => {
        offset = offset + step > limit ? 0 : offset + step;
        list.scrollTop = offset;
        return declare(offset);
    });
    if (!kinds.has("inside") || !kinds.has("past")) bench.fail("the table's frames were all of one kind");

    // Checked once the frames are done, so it costs none of them: the rows
    // that reach into the window exist where they belong, in their colors.
    if (list.scrollTop !== offset) bench.fail(`the list is at ${list.scrollTop}, not ${offset}`);
    const [top, bottom] = showing(offset);
    const view = list.getBoundingClientRect();
    let colorsMatch = true;
    let quads = 0;
    for (const [r, element] of live) {
        const box = element.getBoundingClientRect();
        if (box.bottom <= view.top || box.top >= view.bottom) continue;
        quads += 1 + cells;
        if (getComputedStyle(element).backgroundColor !== (r % 2 === 0 ? "rgb(32, 32, 32)" : "rgb(38, 38, 38)")) colorsMatch = false;
        for (let index = 0; index < cells; index++) {
            if (getComputedStyle(element.children[index]).backgroundColor !== bench.rgb((r * 31 + index * 17) & 0xffffff)) colorsMatch = false;
        }
    }
    if (quads !== (bottom - top) * (1 + cells)) bench.fail(`${quads / (1 + cells)} rows show, not ${bottom - top}`);

    const report = (name) => {
        const samples = kinds.get(name);
        return { ...bench.stats(samples.frame), ...bench.parts(samples) };
    };
    bench.done(
        {
            ...scene,
            frames,
            warmup,
            offset,
            rows_declared: end - first,
            quads,
            colors_match: colorsMatch,
            inside: report("inside"),
            past: report("past"),
        },
        firstFrame,
    );
})();
