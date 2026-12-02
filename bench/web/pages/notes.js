// The notes app of the benchmark in plain DOM, as a competent web developer
// writes it: the elements of every note's row and of the note are made
// once, a keystroke in the search field hides the rows that do not match, a
// selection moves the `selected` class and fills the note's elements, and
// an edit changes the text of one paragraph and of one row. It is the app
// of examples/notes.zig, from the same sheet, examples/notes.css, and the
// same generator.
//
// notes.html?mode=startup|edits|frames[&action=search|select|edit&frames=N&warmup=N][&state=rust]
//
// startup shows the app and prints what it shows once its first frame is
// up. edits adds a hundred characters to the shown note, one a frame, and
// then prints that. frames times `frames` changes of `action` after
// `warmup` more. With state=rust, which runs in Tauri only, the notes live
// in Tauri's Rust side, and the page asks for them and sends each change
// through Tauri's IPC.
"use strict";

(async () => {
    const mode = bench.param("mode", "frames");
    if (!["startup", "edits", "frames"].includes(mode)) bench.fail(`no mode ${mode}`);
    const action = bench.param("action", "search");
    if (!["search", "select", "edit"].includes(action)) bench.fail(`no action ${action}`);
    const frames = bench.count("frames", 300);
    const warmup = bench.count("warmup", 30);

    const count = 200;
    const searched = "stone candle";
    const typed = "and then ";
    const words = [
        "harbor", "lantern", "quiet", "river", "stone", "maple", "orbit", "copper",
        "meadow", "signal", "winter", "garden", "pocket", "thread", "candle", "valley",
        "summit", "ember", "willow", "compass", "marble", "anchor", "cedar", "drift",
        "falcon", "glacier", "hollow", "island", "juniper", "kettle", "ledger", "mosaic",
        "north", "oak", "pepper", "quarry", "raven", "saddle", "timber", "umber",
        "velvet", "wander", "yarrow", "zephyr", "basil", "cobalt", "dune", "fable",
    ];

    // The notes of every side: Notes.make in examples/notes.zig.
    function makeNotes() {
        let state = 0x2545f491;
        const below = (n) => {
            state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
            return (state >>> 16) % n;
        };
        const phrase = (n) => {
            const out = [];
            for (let i = 0; i < n; i++) {
                const word = words[below(words.length)];
                out.push(i === 0 ? word[0].toUpperCase() + word.slice(1) : word);
            }
            return out.join(" ");
        };
        const notes = [];
        for (let i = 0; i < count; i++) {
            const title = phrase(2 + below(4));
            const paragraphs = [];
            for (let p = 0; p < 3; p++) paragraphs.push(phrase(18 + below(30)) + ".");
            notes.push({ title, paragraphs, hasPicture: i % 10 === 0, lower: "" });
            index(notes[i]);
        }
        return notes;
    }

    // What a search reads, in lower case, made again when the note changes.
    function index(note) {
        note.lower = (note.title + "\n" + note.paragraphs.join("\n")).toLowerCase();
    }

    // The page's state: the notes when the page keeps them, and what it
    // shows either way.
    let notes = null;
    let selected = 0;
    let shownRows = count;

    const list = document.getElementById("list");
    const foot = document.getElementById("foot");
    const search = document.getElementById("search");
    const title = document.getElementById("title");
    const meta = document.getElementById("meta");
    const picture = document.getElementById("picture");
    const paragraphs = Array.from(document.querySelectorAll("#editor .paragraph"));
    const rows = [];

    // The rows, made once from each note's title and first paragraph.
    function makeRows(heads) {
        for (let i = 0; i < heads.length; i++) {
            const row = document.createElement("div");
            row.className = "note-row";
            const head = document.createElement("div");
            head.className = "row-title";
            head.textContent = heads[i].title;
            const snippet = document.createElement("div");
            snippet.className = "row-snippet";
            snippet.textContent = heads[i].snippet;
            row.append(head, snippet);
            row.addEventListener("click", () => select(i));
            list.append(row);
            rows.push({ row, snippet });
        }
        rows[selected].row.classList.add("selected");
    }

    function showCount() {
        foot.textContent = `${shownRows} of ${count} notes`;
    }

    // Shows `note`, whose id is `id`, in the main pane.
    function showNote(id, note) {
        title.textContent = note.title;
        meta.textContent = `Note ${id + 1} of ${count}, 3 paragraphs`;
        picture.hidden = !note.hasPicture;
        for (let p = 0; p < 3; p++) paragraphs[p].textContent = note.paragraphs[p];
    }

    function moveSelection(id) {
        rows[selected].row.classList.remove("selected");
        selected = id;
        rows[selected].row.classList.add("selected");
    }

    // Shows the rows whose note is in `matching`, a set of ids or null for
    // every note.
    function showRows(matching) {
        shownRows = 0;
        for (let i = 0; i < rows.length; i++) {
            const hidden = matching !== null && !matching.has(i);
            if (rows[i].row.hidden !== hidden) rows[i].row.hidden = hidden;
            if (!hidden) shownRows += 1;
        }
        showCount();
    }

    function showEdit(id, paragraph) {
        paragraphs[0].textContent = paragraph;
        rows[id].snippet.textContent = paragraph;
    }

    // The query of keystroke `frame`: Notes.search types `searched` a
    // letter at a time and erases it again.
    function queryAfter(query, frame) {
        const step = frame % (2 * searched.length);
        return step < searched.length ? query + searched[step] : query.slice(0, -1);
    }

    // The note of selection `frame`: Notes.select.
    const selectionOf = (frame) => (frame * 37 + 1) % count;
    const typedOf = (frame) => typed[frame % typed.length];

    // The handlers of a page that keeps the notes.
    function onSearch() {
        const query = search.value.toLowerCase();
        if (query === "") return showRows(null);
        const matching = new Set();
        for (let i = 0; i < notes.length; i++) if (notes[i].lower.includes(query)) matching.add(i);
        showRows(matching);
    }

    function select(id) {
        if (bench.isRust) return selectInRust(id);
        moveSelection(id);
        showNote(id, notes[id]);
    }

    function edit(character) {
        const note = notes[selected];
        const first = note.paragraphs[0];
        note.paragraphs[0] = first.slice(0, -1) + character + first.slice(-1);
        index(note);
        showEdit(selected, note.paragraphs[0]);
    }

    // The same app with its notes in Rust, which answers each command
    // through Tauri's IPC.
    async function selectInRust(id) {
        applySelection(await bench.invoke("notes_select", { id }));
    }

    function applySelection(note) {
        moveSelection(note.id);
        showNote(note.id, note);
    }

    function applySearch(query, buffer) {
        search.value = query;
        showRows(query === "" ? null : new Set(new Uint32Array(buffer)));
    }

    if (bench.isRust) {
        makeRows(await bench.invoke("notes_list"));
        const note = await bench.invoke("notes_open");
        selected = note.id;
        showNote(note.id, note);
        search.addEventListener("input", async () => {
            const query = search.value;
            applySearch(query, await bench.invoke("notes_search", { query }));
        });
    } else {
        notes = makeNotes();
        makeRows(notes.map((note) => ({ title: note.title, snippet: note.paragraphs[0] })));
        showNote(selected, notes[selected]);
        search.addEventListener("input", onSearch);
    }
    showCount();

    // The menu under the last button of the toolbar, which a press outside
    // it or Escape closes.
    const more = document.getElementById("more");
    const menu = document.getElementById("menu");
    more.addEventListener("click", () => {
        menu.hidden = !menu.hidden;
    });
    for (const item of menu.children) item.addEventListener("click", () => (menu.hidden = true));
    document.addEventListener("mousedown", (event) => {
        if (!menu.hidden && !menu.contains(event.target) && !more.contains(event.target)) menu.hidden = true;
    });
    document.addEventListener("keydown", (event) => {
        if (event.key === "Escape") menu.hidden = true;
    });

    const firstFrame = await bench.afterFrame();

    // What the page shows beside what the state says it should, so that a
    // wrong frame fails the run: the same fields as the other sides print.
    async function check() {
        const truth = bench.isRust
            ? await bench.invoke("notes_state")
            : {
                  query: search.value,
                  rows: search.value === "" ? count : notes.filter((note) => note.lower.includes(search.value.toLowerCase())).length,
                  selected,
                  title: notes[selected].title,
                  paragraph_bytes: notes[selected].paragraphs[0].length,
              };
        const visible = rows.filter((entry) => !entry.row.hidden).length;
        const shown = rows.findIndex((entry) => entry.row.classList.contains("selected"));
        return {
            notes: rows.length,
            query: truth.query,
            rows: visible,
            shown,
            title: title.textContent,
            paragraph_bytes: paragraphs[0].textContent.length,
            output_matches:
                visible === truth.rows &&
                foot.textContent === `${truth.rows} of ${count} notes` &&
                shown === truth.selected &&
                title.textContent === truth.title &&
                paragraphs[0].textContent.length === truth.paragraph_bytes &&
                search.value === truth.query,
        };
    }

    if (mode === "startup") return bench.ready({ app: "notes", ...(await check()) }, firstFrame);

    // One change of `kind` a frame. A page that keeps the notes changes
    // them in the frame's callback and lets the frame render it. A page
    // whose notes are in Rust sends the change and puts the answer in the
    // DOM in the callback of the frame after, as `bench.runIpcFrames` says.
    let query = "";
    const steps = {
        search(frame) {
            query = queryAfter(query, frame);
            search.value = query;
            search.dispatchEvent(new Event("input"));
        },
        select(frame) {
            select(selectionOf(frame));
        },
        edit(frame) {
            edit(typedOf(frame));
        },
    };
    const requests = {
        search(frame) {
            query = queryAfter(query, frame);
            const asked = query;
            return bench.invoke("notes_search", { query: asked }).then((buffer) => ({ asked, buffer }));
        },
        select(frame) {
            return bench.invoke("notes_select", { id: selectionOf(frame) });
        },
        edit(frame) {
            return bench.invoke("notes_edit", { character: typedOf(frame) });
        },
    };
    const applies = {
        search: ({ asked, buffer }) => applySearch(asked, buffer),
        select: applySelection,
        edit: ({ id, paragraph }) => showEdit(id, paragraph),
    };

    // Runs `n` changes of `kind` after `skip` more, and returns the samples
    // and the start of the last change, as a performance.now() time.
    async function run(kind, n, skip) {
        let lastStart = 0;
        if (bench.isRust) {
            const samples = await bench.runIpcFrames(n, skip, (frame) => {
                if (frame === n + skip - 1) lastStart = performance.now();
                return requests[kind](frame);
            }, applies[kind]);
            return { samples, lastStart };
        }
        const samples = (
            await bench.runFrames(n, skip, (frame) => {
                if (frame === n + skip - 1) lastStart = performance.now();
                steps[kind](frame);
            })
        ).get("all");
        return { samples, lastStart };
    }

    if (mode === "edits") {
        const { lastStart } = await run("edit", 100, 0);
        return bench.ready({ app: "notes-edited", edits: 100, ...(await check()) }, lastStart);
    }

    let ipc = {};
    if (bench.isRust) ipc.ipc_noop_mean_ns = await bench.ipcRoundTripNs(200);
    const { samples } = await run(action, frames, warmup);
    if (bench.isRust) {
        ipc = { ...ipc, state: "rust", ipc_mean_ns: bench.stats(samples.ipc).mean_ns, render_mean_ns: bench.stats(samples.render).mean_ns };
    } else {
        ipc = bench.parts(samples);
    }
    bench.done({ scene: "notes", action, frames, warmup, ...bench.stats(samples.frame), ...ipc, ...(await check()) }, firstFrame);
})();
