// Opens one page of ../pages in a window and copies what the page reports
// to stdout.
//
// usage: electron . <page> <query>
//
// The pages come from a scheme of this app's own that sends the headers of
// cross-origin isolation, because Chromium coarsens performance.now() to
// 100 microseconds in a page without them and to 5 with them. A line that
// holds "done":true ends the app with code 0, and a line that starts with
// "error:" ends it with code 1.
"use strict";

const { app, BrowserWindow, Menu, protocol } = require("electron");
const fs = require("node:fs/promises");
const path = require("node:path");
// Electron keeps its own switches in argv, before and after the path of
// this app, and the page and its query follow that path.
const after = process.argv.slice(process.argv.findIndex((arg) => path.resolve(arg) === app.getAppPath()) + 1);
const [page, query = ""] = after.filter((arg) => !arg.startsWith("--"));
if (!page) {
    process.stderr.write("usage: electron . <page> <query>\n");
    process.exit(2);
}

const pages = path.join(__dirname, "..", "pages");
const types = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".png": "image/png" };

// A menu bar would take height from the page.
Menu.setApplicationMenu(null);
protocol.registerSchemesAsPrivileged([{ scheme: "bench", privileges: { standard: true, secure: true } }]);

app.whenReady().then(() => {
    protocol.handle("bench", async (request) => {
        const file = path.join(pages, path.normalize(new URL(request.url).pathname));
        if (!file.startsWith(pages + path.sep)) return new Response("outside the pages", { status: 403 });
        try {
            return new Response(await fs.readFile(file), {
                headers: {
                    "content-type": types[path.extname(file)] ?? "application/octet-stream",
                    "cross-origin-opener-policy": "same-origin",
                    "cross-origin-embedder-policy": "require-corp",
                },
            });
        } catch (error) {
            return new Response(String(error), { status: 404 });
        }
    });

    const window = new BrowserWindow({
        width: 1280,
        height: 720,
        show: true,
        webPreferences: { backgroundThrottling: false, contextIsolation: true, sandbox: true },
    });
    window.webContents.on("console-message", (event) => {
        const line = event.message;
        if (line.startsWith("error:")) {
            process.stderr.write(`web-bench-electron:${line.slice("error:".length)}\n`);
            app.exit(1);
        } else if (line.startsWith("{")) {
            process.stdout.write(line + "\n");
            if (line.includes('"done":true')) app.exit(0);
        }
    });
    window.webContents.on("render-process-gone", (_event, details) => {
        process.stderr.write(`web-bench-electron: the page's process ended: ${details.reason}\n`);
        app.exit(1);
    });
    window.loadURL(`bench://pages/${page}?${query}`);
});
