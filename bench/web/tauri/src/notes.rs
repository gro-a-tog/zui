//! The notes app of the benchmark with its notes in Rust, as a Tauri app
//! keeps its state: `notes.html?state=rust` asks for the rows and the shown
//! note when it starts, and sends each keystroke, selection and edit here
//! through Tauri's IPC, then puts the answer in the DOM.
//!
//! The notes come from the generator of every side, `Notes.make` in
//! `examples/notes.zig`, and each command changes them as that file's
//! `Notes.search`, `Notes.select` and `Notes.edit` do.

use std::sync::Mutex;

use serde::Serialize;

/// The words of every title and paragraph.
const WORDS: [&str; 48] = [
    "harbor", "lantern", "quiet", "river", "stone", "maple", "orbit", "copper", "meadow", "signal",
    "winter", "garden", "pocket", "thread", "candle", "valley", "summit", "ember", "willow",
    "compass", "marble", "anchor", "cedar", "drift", "falcon", "glacier", "hollow", "island",
    "juniper", "kettle", "ledger", "mosaic", "north", "oak", "pepper", "quarry", "raven", "saddle",
    "timber", "umber", "velvet", "wander", "yarrow", "zephyr", "basil", "cobalt", "dune", "fable",
];

const COUNT: usize = 200;

struct Note {
    title: String,
    paragraphs: [String; 3],
    has_picture: bool,
    /// The title and the paragraphs in lower case, which a search reads.
    lower: String,
}

impl Note {
    fn index(&mut self) {
        self.lower = format!("{}\n{}", self.title, self.paragraphs.join("\n")).to_lowercase();
    }
}

/// The notes, the last query and which note shows.
pub struct Notes {
    items: Vec<Note>,
    query: String,
    selected: usize,
}

/// The generator of every side: a linear congruential generator of 32 bits.
struct Lcg(u32);

impl Lcg {
    fn below(&mut self, n: u32) -> u32 {
        self.0 = self.0.wrapping_mul(1664525).wrapping_add(1013904223);
        (self.0 >> 16) % n
    }

    fn phrase(&mut self, n: u32) -> String {
        let mut out = String::new();
        for i in 0..n {
            let word = WORDS[self.below(WORDS.len() as u32) as usize];
            if i == 0 {
                out.push(word.as_bytes()[0].to_ascii_uppercase() as char);
                out.push_str(&word[1..]);
            } else {
                out.push(' ');
                out.push_str(word);
            }
        }
        out
    }
}

impl Default for Notes {
    fn default() -> Self {
        let mut lcg = Lcg(0x2545_f491);
        let items = (0..COUNT)
            .map(|i| {
                let n = 2 + lcg.below(4);
                let title = lcg.phrase(n);
                let paragraphs = std::array::from_fn(|_| {
                    let n = 18 + lcg.below(30);
                    lcg.phrase(n) + "."
                });
                let mut note = Note {
                    title,
                    paragraphs,
                    has_picture: i % 10 == 0,
                    lower: String::new(),
                };
                note.index();
                note
            })
            .collect();
        Self {
            items,
            query: String::new(),
            selected: 0,
        }
    }
}

impl Notes {
    fn matches(&self) -> impl Iterator<Item = usize> + '_ {
        let query = self.query.to_lowercase();
        self.items
            .iter()
            .enumerate()
            .filter(move |(_, note)| note.lower.contains(&query))
            .map(|(i, _)| i)
    }

    fn shown(&self) -> Shown<'_> {
        let note = &self.items[self.selected];
        Shown {
            id: self.selected,
            title: &note.title,
            paragraphs: &note.paragraphs,
            has_picture: note.has_picture,
        }
    }
}

#[derive(Serialize)]
pub struct Row<'a> {
    title: &'a str,
    snippet: &'a str,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Shown<'a> {
    id: usize,
    title: &'a str,
    paragraphs: &'a [String; 3],
    has_picture: bool,
}

#[derive(Serialize)]
pub struct Edited<'a> {
    id: usize,
    paragraph: &'a str,
}

/// What the state says the page should show, which the page checks itself
/// against once its frames are done.
#[derive(Serialize)]
pub struct Truth<'a> {
    query: &'a str,
    rows: usize,
    selected: usize,
    title: &'a str,
    paragraph_bytes: usize,
}

/// Every note's title and first paragraph, for the rows the page makes
/// when it starts.
#[tauri::command]
pub fn notes_list(notes: tauri::State<'_, Mutex<Notes>>) -> tauri::ipc::Response {
    let notes = notes.lock().unwrap();
    let rows: Vec<Row> = notes
        .items
        .iter()
        .map(|note| Row {
            title: &note.title,
            snippet: &note.paragraphs[0],
        })
        .collect();
    json(&rows)
}

/// The note that shows.
#[tauri::command]
pub fn notes_open(notes: tauri::State<'_, Mutex<Notes>>) -> tauri::ipc::Response {
    json(&notes.lock().unwrap().shown())
}

/// Takes the field's new text and returns the notes that hold it, as
/// little-endian 32-bit ids, the fastest form Tauri sends.
#[tauri::command]
pub fn notes_search(notes: tauri::State<'_, Mutex<Notes>>, query: String) -> tauri::ipc::Response {
    let mut notes = notes.lock().unwrap();
    notes.query = query;
    let bytes: Vec<u8> = notes
        .matches()
        .flat_map(|i| (i as u32).to_le_bytes())
        .collect();
    tauri::ipc::Response::new(bytes)
}

/// Shows note `id`, and returns it.
#[tauri::command]
pub fn notes_select(
    notes: tauri::State<'_, Mutex<Notes>>,
    id: usize,
) -> Result<tauri::ipc::Response, String> {
    let mut notes = notes.lock().unwrap();
    if id >= notes.items.len() {
        return Err(format!("no note {id}"));
    }
    notes.selected = id;
    Ok(json(&notes.shown()))
}

/// Types `character` at the end of the first paragraph of the shown note,
/// before its full stop, and returns the paragraph.
#[tauri::command]
pub fn notes_edit(
    notes: tauri::State<'_, Mutex<Notes>>,
    character: String,
) -> tauri::ipc::Response {
    let mut notes = notes.lock().unwrap();
    let id = notes.selected;
    let note = &mut notes.items[id];
    let at = note.paragraphs[0].len() - 1;
    note.paragraphs[0].insert_str(at, &character);
    note.index();
    json(&Edited {
        id,
        paragraph: &note.paragraphs[0],
    })
}

#[tauri::command]
pub fn notes_state(notes: tauri::State<'_, Mutex<Notes>>) -> tauri::ipc::Response {
    let notes = notes.lock().unwrap();
    let note = &notes.items[notes.selected];
    json(&Truth {
        query: &notes.query,
        rows: notes.matches().count(),
        selected: notes.selected,
        title: &note.title,
        paragraph_bytes: note.paragraphs[0].len(),
    })
}

/// `value` as JSON, which the page's `invoke` parses, serialized here
/// rather than by Tauri so that a borrowed answer needs no copy.
fn json(value: &impl Serialize) -> tauri::ipc::Response {
    tauri::ipc::Response::new(serde_json::to_string(value).unwrap())
}
