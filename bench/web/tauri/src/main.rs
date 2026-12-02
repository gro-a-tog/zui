//! Opens one page of `../pages` in a WebView and copies what the page
//! reports to stdout.
//!
//! usage: web-bench-tauri <page> <query>
//!
//! The page calls the `report` command with each line it prints. A line
//! that starts with `{` and holds `"done":true` ends the app with code 0,
//! and a line that starts with `error:` ends it with code 1.
//!
//! With `state=rust` in its query, the grid page keeps none of the scene's
//! state. The versions of the cells and the scroll offset live here, as a
//! Tauri app keeps its state in Rust, and every frame the page calls
//! `grid_advance`, which changes the state as `bench/scenes.md` says and
//! returns what changed, in binary, for the page to put in the DOM.
//!
//! `notes.html` with `state=rust` keeps the notes app's notes here, in
//! `notes.rs`.

mod notes;

use std::io::Write;
use std::sync::Mutex;

/// The scene's state, which the page sets up with `grid_init`.
#[derive(Default)]
struct Grid {
    rows: u32,
    cells: u32,
    versions: Vec<u32>,
    offset: u32,
    limit: u32,
}

impl Grid {
    /// The 24-bit color of the cell at `row` and `index`.
    fn color(&self, row: u32, index: u32) -> u32 {
        let version = self.versions[(row * self.cells + index) as usize];
        (row.wrapping_mul(31).wrapping_add(index * 17).wrapping_add(version)) & 0xff_ffff
    }
}

#[tauri::command]
fn report(app: tauri::AppHandle, line: String) {
    if let Some(message) = line.strip_prefix("error:") {
        eprintln!("web-bench-tauri:{message}");
        app.exit(1);
        return;
    }
    let mut out = std::io::stdout().lock();
    let _ = writeln!(out, "{line}");
    let _ = out.flush();
    if line.contains("\"done\":true") {
        app.exit(0);
    }
}

/// An empty command, whose round trip the page times to show the cost of
/// the IPC alone.
#[tauri::command]
fn noop() {}

#[tauri::command]
fn grid_init(grid: tauri::State<'_, Mutex<Grid>>, rows: u32, cells: u32, limit: u32) {
    let mut grid = grid.lock().unwrap();
    *grid = Grid { rows, cells, versions: vec![0; (rows * cells) as usize], offset: 0, limit };
}

/// Changes the state for frame `frame` of `variant` and returns what
/// changed as little-endian 32-bit words: every cell's color for `rebuild`
/// and `text`, the index and color of the one cell for `one-cell`, and the
/// offset for `scroll`.
#[tauri::command]
fn grid_advance(grid: tauri::State<'_, Mutex<Grid>>, variant: String, frame: u32) -> Result<tauri::ipc::Response, String> {
    let mut grid = grid.lock().unwrap();
    let mut words: Vec<u32> = Vec::new();
    match variant.as_str() {
        "rebuild" | "text" => {
            grid.versions.fill(frame);
            words.reserve((grid.rows * grid.cells) as usize);
            for row in 0..grid.rows {
                for index in 0..grid.cells {
                    words.push(grid.color(row, index));
                }
            }
        }
        "one-cell" => {
            let i = frame % (grid.rows * grid.cells);
            grid.versions[i as usize] += 1;
            words.push(i);
            words.push(grid.color(i / grid.cells, i % grid.cells));
        }
        "scroll" => {
            grid.offset = if grid.offset + 3 > grid.limit { 0 } else { grid.offset + 3 };
            words.push(grid.offset);
        }
        other => return Err(format!("no variant {other}")),
    }
    let bytes: Vec<u8> = words.iter().flat_map(|word| word.to_le_bytes()).collect();
    Ok(tauri::ipc::Response::new(bytes))
}

/// Every cell's version, so that the page can check the colors it shows.
#[tauri::command]
fn grid_versions(grid: tauri::State<'_, Mutex<Grid>>) -> tauri::ipc::Response {
    let grid = grid.lock().unwrap();
    tauri::ipc::Response::new(grid.versions.iter().flat_map(|word| word.to_le_bytes()).collect::<Vec<u8>>())
}

fn main() {
    let mut args = std::env::args().skip(1);
    let (Some(page), query) = (args.next(), args.next().unwrap_or_default()) else {
        eprintln!("usage: web-bench-tauri <page> <query>");
        std::process::exit(2);
    };
    tauri::Builder::default()
        .manage(Mutex::new(Grid::default()))
        .manage(Mutex::new(notes::Notes::default()))
        .invoke_handler(tauri::generate_handler![
            report,
            noop,
            grid_init,
            grid_advance,
            grid_versions,
            notes::notes_list,
            notes::notes_open,
            notes::notes_search,
            notes::notes_select,
            notes::notes_edit,
            notes::notes_state
        ])
        .setup(move |app| {
            let url = format!("tauri://localhost/{page}?{query}").parse()?;
            tauri::WebviewWindowBuilder::new(app, "main", tauri::WebviewUrl::CustomProtocol(url))
                .title("web-bench")
                .inner_size(1280.0, 720.0)
                .decorations(false)
                .build()?;
            Ok(())
        })
        .run(tauri::generate_context!())
        .unwrap_or_else(|error| {
            eprintln!("web-bench-tauri: {error}");
            std::process::exit(1);
        });
}
