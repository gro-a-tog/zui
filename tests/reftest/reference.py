"""Renders each reference test's page with WebKitGTK and saves a PNG.

usage: reference.py <out-dir> <font-dir> <test.html>...

Each page is loaded in a WebKit view of 400 by 300 pixels at scale 1, with
`<font-dir>` as its base, so that `url("InterVariable.ttf")` in its
`@font-face` finds the typeface zui draws with. Once the page and its fonts
have loaded, the view's visible region goes to `<out-dir>/<name>.png`, where
`<name>` is the directory that holds the page.

The view sits in an offscreen window, but GTK still needs a display. The
script runs only as a client of the isolated compositor of the `verify-zui`
skill, and refuses any other display, so that it never reaches the owner's
desktop.
"""

import os
import sys

WIDTH = 400
HEIGHT = 300


def refuse_foreign_display():
    """Exits unless the display is the one compositor.sh made for us."""
    runtime = os.environ.get("XDG_RUNTIME_DIR", "")
    socket = os.path.join(runtime, os.environ.get("WAYLAND_DISPLAY", "") or "-")
    isolated = os.path.basename(runtime.rstrip("/")).startswith("zui-verify.")
    if not isolated or not os.path.exists(socket):
        sys.exit(
            "reference.py: refusing to run outside the isolated compositor; "
            "start it with .claude/skills/verify-zui/scripts/compositor.sh "
            "or run `zig build reftest`"
        )


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__.strip().splitlines()[2])
    refuse_foreign_display()
    # cage serves an X display through Xwayland too. GTK takes the Wayland
    # socket checked above and nothing else.
    os.environ.pop("DISPLAY", None)
    os.environ["GDK_BACKEND"] = "wayland"
    os.environ["NO_AT_BRIDGE"] = "1"

    import gi

    gi.require_version("Gtk", "3.0")
    gi.require_version("WebKit2", "4.1")
    from gi.repository import GLib, Gtk, WebKit2

    out_dir, font_dir = sys.argv[1], os.path.abspath(sys.argv[2])
    pages = sys.argv[3:]
    base_uri = GLib.filename_to_uri(font_dir + "/", None)

    window = Gtk.OffscreenWindow()
    window.set_default_size(WIDTH, HEIGHT)
    view = WebKit2.WebView()
    view.set_size_request(WIDTH, HEIGHT)
    settings = view.get_settings()
    settings.set_allow_file_access_from_file_urls(True)
    settings.set_enable_javascript(True)
    window.add(view)
    window.show_all()

    failures = []
    state = {"index": -1}

    def next_page():
        state["index"] += 1
        if state["index"] == len(pages):
            Gtk.main_quit()
            return
        path = pages[state["index"]]
        with open(path, encoding="utf-8") as page:
            view.load_html(page.read(), base_uri)

    def on_load_changed(_view, event):
        if event != WebKit2.LoadEvent.FINISHED:
            return
        # Load every face the page declares, whether or not its text uses
        # it, then wait two frames, so the snapshot shows text in Inter and
        # not in a fallback.
        view.call_async_javascript_function(
            "await Promise.all([...document.fonts].map(face => face.load()));"
            "await document.fonts.ready;"
            "await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));"
            "return document.fonts.check('16px Inter');",
            -1, None, None, None, None, on_fonts_ready, None)

    def on_fonts_ready(_view, result, _data):
        path = pages[state["index"]]
        try:
            has_inter = view.call_async_javascript_function_finish(result).to_boolean()
        except GLib.Error as err:
            has_inter = False
            print(f"reference.py: {path}: {err.message}", file=sys.stderr)
        if not has_inter:
            failures.append(f"{path}: Inter did not load")
        view.get_snapshot(WebKit2.SnapshotRegion.VISIBLE, WebKit2.SnapshotOptions(0), None, on_snapshot, None)

    def on_snapshot(_view, result, _data):
        path = pages[state["index"]]
        name = os.path.basename(os.path.dirname(os.path.abspath(path)))
        surface = view.get_snapshot_finish(result)
        size = (surface.get_width(), surface.get_height())
        if size != (WIDTH, HEIGHT):
            failures.append(f"{path}: the snapshot is {size[0]}x{size[1]}, not {WIDTH}x{HEIGHT}")
        surface.write_to_png(os.path.join(out_dir, name + ".png"))
        next_page()

    view.connect("load-changed", on_load_changed)
    os.makedirs(out_dir, exist_ok=True)
    GLib.idle_add(next_page)
    Gtk.main()
    for failure in failures:
        print("reference.py: " + failure, file=sys.stderr)
    with open(os.path.join(out_dir, "status"), "w", encoding="utf-8") as status:
        status.write("failed\n" if failures else "ok\n")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
