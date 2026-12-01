// What every page of the web side shares: its parameters, how it times a
// frame, and how it hands a line to the app that loaded it.
//
// One sample is what bench/scenes.md calls one: from the change of state to
// a finished frame. A frame starts in a requestAnimationFrame callback,
// which makes the change, and ends when a message posted from that callback
// arrives. The browser runs that message after the rendering steps of the
// frame, its style, layout, paint and commit, so the sample holds them and
// leaves out the raster and the GPU, which run on other threads.
"use strict";

const bench = (() => {
    const query = new URLSearchParams(location.search);

    // The app that loaded the page: the Electron main process reads the
    // console, and Tauri takes a command. `state=rust` keeps the scene's
    // state in Tauri's Rust side, which is a side of its own.
    const isRust = query.get("state") === "rust";
    const lib = window.__TAURI__ ? (isRust ? "tauri-ipc" : "tauri") : "electron";
    if (isRust && !window.__TAURI__) throw new Error("state=rust runs in Tauri only");

    function invoke(command, args) {
        return window.__TAURI__.core.invoke(command, args);
    }

    function send(line) {
        console.log(line);
        if (window.__TAURI__) window.__TAURI__.core.invoke("report", { line });
    }

    function fail(message) {
        send(`error: ${message}`);
        throw new Error(message);
    }

    window.addEventListener("error", (event) => send(`error: ${event.message} at ${event.filename}:${event.lineno}`));
    window.addEventListener("unhandledrejection", (event) => send(`error: ${event.reason}`));

    function param(name, fallback) {
        return query.get(name) ?? fallback;
    }

    function count(name, fallback) {
        const value = Number(param(name, fallback));
        if (!Number.isInteger(value) || value < 0) fail(`${name} must be a whole number, not ${param(name)}`);
        return value;
    }

    // The scenes are 1920 by 1080 logical pixels. The window of the isolated
    // compositor is smaller, so the scene keeps its size for layout and a
    // transform scales it down to fit, which changes no layout.
    function fit(root) {
        root.style.width = "1920px";
        root.style.height = "1080px";
        root.style.transformOrigin = "0 0";
        const scale = () => {
            root.style.transform = `scale(${Math.min(innerWidth / 1920, innerHeight / 1080)})`;
        };
        scale();
        addEventListener("resize", scale);
    }

    // The finest step performance.now() takes here. A browser coarsens the
    // clock, and a page that is cross-origin isolated gets a finer one.
    function timerResolutionNs() {
        let finest = Infinity;
        let last = performance.now();
        for (let i = 0; i < 200000; i++) {
            const now = performance.now();
            if (now > last) {
                finest = Math.min(finest, now - last);
                last = now;
            }
        }
        return Math.round(finest * 1e6);
    }

    // A message to the page's own window, which runs as a task after the
    // rendering steps of the frame that posted it. A MessageChannel would
    // do in Chromium, but WebKit carries its messages through another
    // process and delivers them a frame late.
    const token = "bench-frame-end";
    let onFrameEnd = null;
    addEventListener("message", (event) => {
        if (event.source === window && event.data === token && onFrameEnd) onFrameEnd(performance.now());
    });
    const endFrame = () => postMessage(token, "*");

    // Resolves after the next frame has finished its rendering steps.
    function afterFrame() {
        return new Promise((resolve) => {
            onFrameEnd = resolve;
            requestAnimationFrame(endFrame);
        });
    }

    // WebKitGTK steps performance.now() by a whole millisecond, even when
    // the page is cross-origin isolated, so one sample there is a count of
    // clock steps. A frame that starts at a random point between two steps
    // makes that count right on average, and the page then reports the mean
    // of its samples as well as their median. The wait before the start is
    // a spin of a random length, timed against the clock beforehand, and it
    // falls outside the sample.
    let resolutionNs = null;
    let spinsPerStep = 0;
    function clock() {
        if (resolutionNs === null) {
            resolutionNs = timerResolutionNs();
            if (resolutionNs >= 100000) {
                const steps = 20;
                let spins = 0;
                let edge = performance.now();
                while (performance.now() === edge);
                edge = performance.now();
                while (performance.now() < edge + steps * (resolutionNs / 1e6)) spins++;
                spinsPerStep = spins / steps;
            }
        }
        return resolutionNs;
    }

    function dither() {
        if (spinsPerStep === 0) return;
        const edge = performance.now();
        while (performance.now() === edge);
        const spins = Math.floor(Math.random() * spinsPerStep);
        for (let i = 0; i < spins; i++) performance.now();
    }

    // Runs `warmup` frames and then `frames` more, each `step(frame)` in a
    // requestAnimationFrame callback, and returns the samples of the last
    // `frames` in nanoseconds: the whole frame, the part `step` took, and
    // the style and layout after it. The rest of a frame is paint and commit.
    // `step` may return a kind, and the samples are then kept apart by kind.
    function runFrames(frames, warmup, step) {
        clock();
        return new Promise((resolve) => {
            const total = warmup + frames;
            const kinds = new Map();
            let frame = 0;
            let start = 0;
            let script = 0;
            let layout = 0;
            let kind = "all";
            onFrameEnd = (end) => {
                if (frame >= warmup) {
                    if (!kinds.has(kind)) kinds.set(kind, { frame: [], script: [], layout: [] });
                    const samples = kinds.get(kind);
                    samples.frame.push(Math.round((end - start) * 1e6));
                    samples.script.push(Math.round((script - start) * 1e6));
                    samples.layout.push(Math.round((layout - script) * 1e6));
                }
                frame += 1;
                if (frame < total) requestAnimationFrame(tick);
                else resolve(kinds);
            };
            function tick() {
                dither();
                start = performance.now();
                kind = step(frame) ?? "all";
                script = performance.now();
                // Reading a box's size makes the browser restyle and lay out
                // now rather than later in the frame, which leaves the work
                // the same and shows how much of it is style and layout.
                void document.body.offsetHeight;
                layout = performance.now();
                endFrame();
            }
            requestAnimationFrame(tick);
        });
    }

    // Runs frames whose change comes from Tauri's Rust side. A frame's
    // `request(frame)` calls a command, which changes the state in Rust and
    // returns what changed. The page keeps the result as it arrives and
    // puts it in the DOM with `apply(result)` in the next
    // requestAnimationFrame callback, as an app batches its DOM writes, so
    // the browser has nothing to render between the two. A sample is the
    // time from the call to the result's arrival, which holds both
    // crossings of the IPC and the work in Rust, and the time from the
    // start of that callback to the end of its frame. The wait for the
    // display's next frame between the two is left out, as the other sides
    // leave it out.
    function runIpcFrames(frames, warmup, request, apply) {
        clock();
        return new Promise((resolve, reject) => {
            const total = warmup + frames;
            const samples = { frame: [], ipc: [], render: [] };
            let frame = 0;
            let start = 0;
            let arrived = 0;
            let renderStart = 0;
            let result = null;
            onFrameEnd = (end) => {
                if (frame >= warmup) {
                    samples.ipc.push(Math.round((arrived - start) * 1e6));
                    samples.render.push(Math.round((end - renderStart) * 1e6));
                    samples.frame.push(Math.round((arrived - start + end - renderStart) * 1e6));
                }
                frame += 1;
                if (frame < total) requestAnimationFrame(tick);
                else resolve(samples);
            };
            function tick() {
                dither();
                start = performance.now();
                request(frame).then((value) => {
                    arrived = performance.now();
                    result = value;
                    requestAnimationFrame(render);
                }, reject);
            }
            function render() {
                dither();
                renderStart = performance.now();
                apply(result);
                endFrame();
            }
            requestAnimationFrame(tick);
        });
    }

    // The mean round trip of an empty command, over `count` calls.
    async function ipcRoundTripNs(count) {
        clock();
        let total = 0;
        for (let i = 0; i < count; i++) {
            dither();
            const start = performance.now();
            await invoke("noop");
            total += performance.now() - start;
        }
        return Math.round((total / count) * 1e6);
    }

    // The sample below which `percent` of the sorted samples fall, as both
    // other sides compute it.
    function percentile(sorted, percent) {
        return sorted[Math.max(Math.ceil((sorted.length * percent) / 100), 1) - 1];
    }

    function stats(samples) {
        const sorted = Float64Array.from(samples).sort();
        return {
            frames: sorted.length,
            median_ns: percentile(sorted, 50),
            p10_ns: percentile(sorted, 10),
            p90_ns: percentile(sorted, 90),
            min_ns: sorted[0],
            max_ns: sorted[sorted.length - 1],
            mean_ns: Math.round(sorted.reduce((sum, sample) => sum + sample, 0) / sorted.length),
        };
    }

    // The medians of the parts of a frame.
    function parts(samples) {
        return { script_median_ns: stats(samples.script).median_ns, layout_median_ns: stats(samples.layout).median_ns };
    }

    // The fields every line of the web side carries, besides its scene's own.
    function common(firstFrame) {
        return {
            lib,
            engine: navigator.userAgent,
            cross_origin_isolated: window.crossOriginIsolated === true,
            timer_resolution_ns: clock(),
            first_frame_epoch_ms: performance.timeOrigin + firstFrame,
        };
    }

    // Prints the line of `mode=startup`, which says the scene is up and
    // keeps the window open until the runner ends it.
    function ready(scene, firstFrame) {
        send(JSON.stringify({ kind: "startup", ...scene, ...common(firstFrame) }));
    }

    function done(result, firstFrame) {
        send(JSON.stringify({ ...result, ...common(firstFrame), done: true }));
    }

    // The color whose 24-bit RGB value is `value`, as CSS writes it and as
    // getComputedStyle reads it back.
    function hex(value) {
        return "#" + (value & 0xffffff).toString(16).padStart(6, "0");
    }

    function rgb(value) {
        return `rgb(${(value >> 16) & 255}, ${(value >> 8) & 255}, ${value & 255})`;
    }

    // The elements under `root` and `root` itself, and those with a painted
    // background, which are the rectangles of the scene.
    function countRects(root) {
        const all = [root, ...root.querySelectorAll("*")];
        const painted = all.filter((element) => {
            const background = getComputedStyle(element).backgroundColor;
            return background !== "rgba(0, 0, 0, 0)" && background !== "transparent";
        });
        return { elements: all.length, quads: painted.length };
    }

    return { isRust, invoke, param, count, fail, fit, afterFrame, runFrames, runIpcFrames, ipcRoundTripNs, stats, parts, ready, done, hex, rgb, countRects };
})();
