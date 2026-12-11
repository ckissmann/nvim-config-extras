//! quickopen_core — nativer Kern für quickopen.nvim
//!
//! Wird von Neovim direkt als Lua-Modul geladen (LuaJIT C-API über mlua).
//! - index():  Dateien parallel im Hintergrund finden (ripgreps `ignore`-Crate, beachtet .gitignore)
//! - query():  Fuzzy-Matching parallel über alle Kerne (nucleo-matcher aus Helix)
//!
//! Lua-API:
//!   core.index(root, { hidden, ignore = {...}, max_depth, follow, force })
//!   core.status(root)            -> { count, scanning, generation }
//!   core.files(root, limit)      -> { "pfad", ... }
//!   core.query(root, q, { limit, boost = {...} }) -> { { path, score, hl = { s1, e1, s2, e2, ... } }, ... }
//!   core.forget(root)
//!   core.grep_start(root, q, { regex, case = "smart"|"sensitive"|"ignore", hidden, ignore, exclude, limit, per_file }) -> id
//!   core.grep_poll(id, offset)   -> { items = { { path, line, col, text, hl }, ... }, done, total, files, truncated }
//!   core.grep_cancel(id)

use grep_matcher::Matcher as _;
use grep_regex::{RegexMatcher, RegexMatcherBuilder};
use grep_searcher::{sinks::UTF8, BinaryDetection, SearcherBuilder};
use ignore::overrides::OverrideBuilder;
use ignore::{WalkBuilder, WalkState};
use mlua::prelude::*;
use nucleo_matcher::pattern::{CaseMatching, Normalization, Pattern};
use nucleo_matcher::{Config, Matcher, Utf32Str};
use rayon::prelude::*;
use std::cmp::Ordering as CmpOrdering;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{channel, Sender};
use std::sync::{Arc, Mutex, OnceLock, RwLock};

// ---------------------------------------------------------------------------
// Index
// ---------------------------------------------------------------------------

#[derive(Default)]
struct Index {
    files: RwLock<Vec<String>>,
    scanning: AtomicBool,
    generation: AtomicU64,
}

#[derive(Clone)]
struct ScanOpts {
    hidden: bool,
    ignore: HashSet<String>, // Datei-/Ordnernamen, egal wo
    globs: Vec<String>,      // gitignore-artige Globs zum Ausschließen (z. B. "src/legacy", "*.min.js")
    max_depth: Option<usize>,
    follow: bool,
}

fn registry() -> &'static Mutex<HashMap<String, Arc<Index>>> {
    static R: OnceLock<Mutex<HashMap<String, Arc<Index>>>> = OnceLock::new();
    R.get_or_init(|| Mutex::new(HashMap::new()))
}

fn get_index(root: &str) -> Option<Arc<Index>> {
    registry().lock().unwrap().get(root).cloned()
}

/// Sammelt Pfade pro Walker-Thread und schickt sie gebündelt; Rest beim Drop.
struct Batcher {
    tx: Sender<Vec<String>>,
    buf: Vec<String>,
}

impl Drop for Batcher {
    fn drop(&mut self) {
        if !self.buf.is_empty() {
            let _ = self.tx.send(std::mem::take(&mut self.buf));
        }
    }
}

fn rel_path(root: &Path, p: &Path) -> Option<String> {
    let rel = p.strip_prefix(root).ok()?;
    let s = rel.to_string_lossy();
    if s.is_empty() {
        return None;
    }
    #[cfg(windows)]
    let s = std::borrow::Cow::Owned(s.replace('\\', "/"));
    Some(s.into_owned())
}

/// Gemeinsamer Walker für Index und Grep (.gitignore, versteckte Dateien, Ausschlüsse)
fn build_walker(root: &Path, opts: &ScanOpts) -> Result<WalkBuilder, String> {
    let mut b = WalkBuilder::new(root);
    b.hidden(!opts.hidden)
        .git_ignore(true)
        .git_global(true)
        .git_exclude(true)
        .ignore(true)
        .parents(true)
        .require_git(false)
        .follow_links(opts.follow)
        .max_depth(opts.max_depth)
        .threads(std::thread::available_parallelism().map(|n| n.get()).unwrap_or(4).min(12));
    let ig = Arc::new(opts.ignore.clone());
    b.filter_entry(move |e| !ig.contains(e.file_name().to_string_lossy().as_ref()));
    if !opts.globs.is_empty() {
        let mut ob = OverrideBuilder::new(root);
        for g in &opts.globs {
            ob.add(&format!("!{}", g.trim_start_matches("./"))).map_err(|e| format!("Glob '{g}': {e}"))?;
        }
        b.overrides(ob.build().map_err(|e| e.to_string())?);
    }
    Ok(b)
}

/// Ausschluss-Einträge aufteilen: reine Namen -> ignore-Set, alles mit / oder Glob-Zeichen -> Globs
fn split_excludes(entries: impl IntoIterator<Item = String>, names: &mut HashSet<String>, globs: &mut Vec<String>) {
    for e in entries {
        let e = e.trim().to_string();
        if e.is_empty() {
            continue;
        }
        let bare = e.trim_end_matches('/');
        if bare.contains('/') || bare.contains(['*', '?', '[', '{']) {
            globs.push(e);
        } else {
            names.insert(bare.to_string());
        }
    }
}

fn walk(root: PathBuf, opts: ScanOpts, tx: Sender<Vec<String>>) {
    let b = match build_walker(&root, &opts) {
        Ok(b) => b,
        Err(_) => return,
    };
    let root = Arc::new(root);
    b.build_parallel().run(|| {
        let root = root.clone();
        let mut batch = Batcher { tx: tx.clone(), buf: Vec::with_capacity(512) };
        Box::new(move |res| {
            if let Ok(entry) = res {
                if entry.file_type().map(|t| t.is_file() || t.is_symlink()).unwrap_or(false) {
                    if let Some(p) = rel_path(&root, entry.path()) {
                        batch.buf.push(p);
                        if batch.buf.len() >= 512 {
                            let _ = batch.tx.send(std::mem::replace(&mut batch.buf, Vec::with_capacity(512)));
                        }
                    }
                }
            }
            WalkState::Continue
        })
    });
}

fn sort_files(files: &mut [String]) {
    // flache Pfade zuerst, dann alphabetisch -> sinnvolle Reihenfolge bei leerer Suche
    files.par_sort_unstable_by(|a, b| {
        let da = a.bytes().filter(|&c| c == b'/').count();
        let db = b.bytes().filter(|&c| c == b'/').count();
        da.cmp(&db).then_with(|| a.cmp(b))
    });
}

fn start_scan(idx: Arc<Index>, root: String, opts: ScanOpts) {
    if idx.scanning.swap(true, Ordering::SeqCst) {
        return; // läuft schon
    }
    std::thread::spawn(move || {
        let (tx, rx) = channel::<Vec<String>>();
        // Erster Scan: Ergebnisse sofort sichtbar machen. Rescan: alte Liste behalten, am Ende tauschen.
        let first = idx.files.read().unwrap().is_empty();
        let walker = std::thread::spawn(move || walk(PathBuf::from(root), opts, tx));
        let mut acc: Vec<String> = Vec::new();
        for batch in rx {
            if first {
                idx.files.write().unwrap().extend(batch);
            } else {
                acc.extend(batch);
            }
        }
        let _ = walker.join();
        {
            let mut files = idx.files.write().unwrap();
            if !first {
                *files = acc;
            }
            sort_files(&mut files);
        }
        idx.generation.fetch_add(1, Ordering::SeqCst);
        idx.scanning.store(false, Ordering::SeqCst);
    });
}

// ---------------------------------------------------------------------------
// Matching
// ---------------------------------------------------------------------------

struct Hit {
    idx: u32,
    score: u32,
}

/// Zeichen-Indizes -> zusammenhängende Byte-Bereiche [start, end)
fn char_indices_to_byte_ranges(s: &str, mut idx: Vec<u32>) -> Vec<u32> {
    idx.sort_unstable();
    idx.dedup();
    let mut out = Vec::with_capacity(idx.len() * 2);
    let mut want = idx.into_iter().peekable();
    for (ci, (bi, ch)) in s.char_indices().enumerate() {
        match want.peek() {
            Some(&w) if w as usize == ci => {
                want.next();
                let (b, e) = (bi as u32, (bi + ch.len_utf8()) as u32);
                if out.last() == Some(&b) {
                    *out.last_mut().unwrap() = e; // an vorherigen Bereich anhängen
                } else {
                    out.push(b);
                    out.push(e);
                }
            }
            Some(_) => {}
            None => break,
        }
    }
    out
}

fn query(idx: &Index, q: &str, limit: usize, boost: &HashSet<String>) -> Vec<(String, u32, Vec<u32>)> {
    let pattern = Pattern::parse(q, CaseMatching::Smart, Normalization::Smart);
    let cfg = Config::DEFAULT.match_paths();
    let files = idx.files.read().unwrap();

    let mut hits: Vec<Hit> = files
        .par_iter()
        .enumerate()
        .map_init(
            || (Matcher::new(cfg.clone()), Vec::<char>::new()),
            |(m, buf), (i, path)| {
                let s = pattern.score(Utf32Str::new(path, buf), m)?;
                // Bonus wie VS Code: Treffer im Dateinamen zählen extra
                let base = path.rfind('/').map(|p| &path[p + 1..]).unwrap_or(path);
                let mut total = s;
                if let Some(bs) = pattern.score(Utf32Str::new(base, buf), m) {
                    total += bs;
                }
                if !boost.is_empty() && boost.contains(path) {
                    total += total / 4 + 16;
                }
                Some(Hit { idx: i as u32, score: total })
            },
        )
        .flatten()
        .collect();

    let cmp = |a: &Hit, b: &Hit| -> CmpOrdering {
        b.score.cmp(&a.score).then_with(|| {
            let (pa, pb) = (&files[a.idx as usize], &files[b.idx as usize]);
            pa.len().cmp(&pb.len()).then_with(|| pa.cmp(pb))
        })
    };
    if hits.len() > limit && limit > 0 {
        hits.select_nth_unstable_by(limit - 1, cmp);
        hits.truncate(limit);
    }
    hits.sort_unstable_by(cmp);

    let mut m = Matcher::new(cfg);
    let mut buf = Vec::new();
    let mut ind = Vec::new();
    hits.into_iter()
        .map(|h| {
            let path = &files[h.idx as usize];
            ind.clear();
            pattern.indices(Utf32Str::new(path, &mut buf), &mut m, &mut ind);
            let ranges = char_indices_to_byte_ranges(path, ind.clone());
            (path.clone(), h.score, ranges)
        })
        .collect()
}


// ---------------------------------------------------------------------------
// Grep (Volltextsuche)
// ---------------------------------------------------------------------------

struct GrepHit {
    path: String,
    line: u64,
    col: u32,
    text: String,
    hl: Vec<u32>,
}

#[derive(Default)]
struct GrepJob {
    hits: Mutex<Vec<GrepHit>>,
    done: AtomicBool,
    cancel: AtomicBool,
    truncated: AtomicBool,
    files: AtomicUsize,
}

fn jobs() -> &'static Mutex<HashMap<u64, Arc<GrepJob>>> {
    static J: OnceLock<Mutex<HashMap<u64, Arc<GrepJob>>>> = OnceLock::new();
    J.get_or_init(|| Mutex::new(HashMap::new()))
}

const MAX_TEXT: usize = 240;

/// Zeile für die Anzeige: Einrückung weg, kürzen, Treffer-Bereiche anpassen
fn display_line(line: &str, ranges: &[(usize, usize)]) -> (String, Vec<u32>, u32) {
    let line = line.trim_end_matches(['\n', '\r']);
    let lead = line.len() - line.trim_start().len();
    let col = ranges.first().map(|r| r.0).unwrap_or(0) as u32;
    let mut start = lead;
    // sehr lange Zeilen: Fenster um den ersten Treffer
    if let Some(&(first, _)) = ranges.first() {
        if first > start + MAX_TEXT / 2 {
            start = first.saturating_sub(MAX_TEXT / 3);
            while !line.is_char_boundary(start) {
                start -= 1;
            }
        }
    }
    let mut end = (start + MAX_TEXT).min(line.len());
    while !line.is_char_boundary(end) {
        end -= 1;
    }
    let text = line[start..end].trim_end().to_string();
    let mut hl = Vec::with_capacity(ranges.len() * 2);
    for &(s, e) in ranges {
        if e <= start || s >= start + text.len() {
            continue;
        }
        let s2 = s.max(start) - start;
        let e2 = e.min(start + text.len()) - start;
        if e2 > s2 {
            hl.push(s2 as u32);
            hl.push(e2 as u32);
        }
    }
    (text, hl, col)
}

struct GrepOpts {
    scan: ScanOpts,
    limit: usize,
    per_file: usize,
}

fn grep_run(job: Arc<GrepJob>, root: PathBuf, matcher: RegexMatcher, opts: GrepOpts) {
    let walker = match build_walker(&root, &opts.scan) {
        Ok(b) => b.build_parallel(),
        Err(_) => {
            job.done.store(true, Ordering::SeqCst);
            return;
        }
    };
    let root = Arc::new(root);
    let (limit, per_file) = (opts.limit, opts.per_file);
    walker.run(|| {
        let job = job.clone();
        let matcher = matcher.clone();
        let root = root.clone();
        let mut searcher = SearcherBuilder::new()
            .binary_detection(BinaryDetection::quit(b'\x00'))
            .line_number(true)
            .build();
        Box::new(move |res| {
            if job.cancel.load(Ordering::Relaxed) {
                return WalkState::Quit;
            }
            let Ok(entry) = res else { return WalkState::Continue };
            if !entry.file_type().map(|t| t.is_file()).unwrap_or(false) {
                return WalkState::Continue;
            }
            let Some(rel) = rel_path(&root, entry.path()) else { return WalkState::Continue };
            let mut local: Vec<GrepHit> = Vec::new();
            let _ = searcher.search_path(
                &matcher,
                entry.path(),
                UTF8(|lnum, line| {
                    let mut ranges = Vec::new();
                    let _ = matcher.find_iter(line.as_bytes(), |m| {
                        ranges.push((m.start(), m.end()));
                        ranges.len() < 64
                    });
                    if !ranges.is_empty() {
                        let (text, hl, col) = display_line(line, &ranges);
                        local.push(GrepHit { path: rel.clone(), line: lnum, col, text, hl });
                    }
                    Ok(local.len() < per_file && !job.cancel.load(Ordering::Relaxed))
                }),
            );
            if !local.is_empty() {
                job.files.fetch_add(1, Ordering::Relaxed);
                let mut hits = job.hits.lock().unwrap();
                let room = limit.saturating_sub(hits.len());
                if local.len() > room {
                    local.truncate(room);
                    job.truncated.store(true, Ordering::Relaxed);
                }
                hits.extend(local);
                if hits.len() >= limit {
                    job.truncated.store(true, Ordering::Relaxed);
                    return WalkState::Quit;
                }
            }
            WalkState::Continue
        })
    });
    job.done.store(true, Ordering::SeqCst);
}

// ---------------------------------------------------------------------------
// Lua-Modul
// ---------------------------------------------------------------------------

fn opt<T: FromLua>(t: &Option<LuaTable>, k: &str) -> LuaResult<Option<T>> {
    match t {
        Some(t) => t.get::<Option<T>>(k),
        None => Ok(None),
    }
}

fn string_set(t: &Option<LuaTable>, k: &str) -> LuaResult<HashSet<String>> {
    let mut set = HashSet::new();
    if let Some(list) = opt::<LuaTable>(t, k)? {
        for v in list.sequence_values::<String>() {
            set.insert(v?);
        }
    }
    Ok(set)
}

#[mlua::lua_module]
fn quickopen_core(lua: &Lua) -> LuaResult<LuaTable> {
    let m = lua.create_table()?;

    m.set(
        "index",
        lua.create_function(|_, (root, o): (String, Option<LuaTable>)| {
            let opts = ScanOpts {
                hidden: opt::<bool>(&o, "hidden")?.unwrap_or(true),
                ignore: string_set(&o, "ignore")?,
                globs: Vec::new(),
                max_depth: opt::<usize>(&o, "max_depth")?,
                follow: opt::<bool>(&o, "follow")?.unwrap_or(false),
            };
            let force = opt::<bool>(&o, "force")?.unwrap_or(false);
            let (idx, fresh) = {
                let mut reg = registry().lock().unwrap();
                match reg.get(&root) {
                    Some(i) => (i.clone(), false),
                    None => {
                        let i = Arc::new(Index::default());
                        reg.insert(root.clone(), i.clone());
                        (i, true)
                    }
                }
            };
            if fresh || force {
                start_scan(idx, root, opts);
            }
            Ok(())
        })?,
    )?;

    m.set(
        "status",
        lua.create_function(|lua, root: String| {
            let t = lua.create_table()?;
            match get_index(&root) {
                Some(i) => {
                    t.set("count", i.files.read().unwrap().len())?;
                    t.set("scanning", i.scanning.load(Ordering::SeqCst))?;
                    t.set("generation", i.generation.load(Ordering::SeqCst))?;
                }
                None => {
                    t.set("count", 0)?;
                    t.set("scanning", false)?;
                    t.set("generation", 0)?;
                }
            }
            Ok(t)
        })?,
    )?;

    m.set(
        "files",
        lua.create_function(|lua, (root, limit): (String, Option<usize>)| {
            let out = lua.create_table()?;
            if let Some(i) = get_index(&root) {
                let files = i.files.read().unwrap();
                let n = limit.unwrap_or(files.len()).min(files.len());
                for (k, f) in files[..n].iter().enumerate() {
                    out.raw_set(k + 1, f.as_str())?;
                }
            }
            Ok(out)
        })?,
    )?;

    m.set(
        "query",
        lua.create_function(|lua, (root, q, o): (String, String, Option<LuaTable>)| {
            let out = lua.create_table()?;
            let Some(i) = get_index(&root) else { return Ok(out) };
            let limit = opt::<usize>(&o, "limit")?.unwrap_or(300);
            let boost = string_set(&o, "boost")?;
            for (k, (path, score, hl)) in query(&i, &q, limit, &boost).into_iter().enumerate() {
                let r = lua.create_table()?;
                r.set("path", path)?;
                r.set("score", score)?;
                r.set("hl", hl)?;
                out.raw_set(k + 1, r)?;
            }
            Ok(out)
        })?,
    )?;

    m.set(
        "forget",
        lua.create_function(|_, root: String| {
            registry().lock().unwrap().remove(&root);
            Ok(())
        })?,
    )?;

    m.set(
        "grep_start",
        lua.create_function(|_, (root, q, o): (String, String, Option<LuaTable>)| {
            let mut names = string_set(&o, "ignore")?;
            let mut globs = Vec::new();
            split_excludes(string_set(&o, "exclude")?, &mut names, &mut globs);
            let regex = opt::<bool>(&o, "regex")?.unwrap_or(false);
            let case = opt::<String>(&o, "case")?.unwrap_or_else(|| "smart".into());
            let mut mb = RegexMatcherBuilder::new();
            mb.fixed_strings(!regex).line_terminator(Some(b'\n'));
            match case.as_str() {
                "sensitive" => mb.case_insensitive(false),
                "ignore" => mb.case_insensitive(true),
                _ => mb.case_smart(true),
            };
            let matcher = mb.build(&q).map_err(|e| LuaError::RuntimeError(e.to_string()))?;
            let opts = GrepOpts {
                scan: ScanOpts {
                    hidden: opt::<bool>(&o, "hidden")?.unwrap_or(true),
                    ignore: names,
                    globs,
                    max_depth: opt::<usize>(&o, "max_depth")?,
                    follow: opt::<bool>(&o, "follow")?.unwrap_or(false),
                },
                limit: opt::<usize>(&o, "limit")?.unwrap_or(2000),
                per_file: opt::<usize>(&o, "per_file")?.unwrap_or(200),
            };
            // Globs vorab prüfen, damit Fehler in Lua ankommen
            build_walker(Path::new(&root), &opts.scan).map_err(LuaError::RuntimeError)?;

            static NEXT: AtomicU64 = AtomicU64::new(1);
            let id = NEXT.fetch_add(1, Ordering::SeqCst);
            let job = Arc::new(GrepJob::default());
            jobs().lock().unwrap().insert(id, job.clone());
            std::thread::spawn(move || grep_run(job, PathBuf::from(root), matcher, opts));
            Ok(id)
        })?,
    )?;

    m.set(
        "grep_poll",
        lua.create_function(|lua, (id, offset): (u64, Option<usize>)| {
            let t = lua.create_table()?;
            let items = lua.create_table()?;
            let job = jobs().lock().unwrap().get(&id).cloned();
            if let Some(job) = job {
                let done = job.done.load(Ordering::SeqCst); // vor dem Lesen, damit nichts fehlt
                let hits = job.hits.lock().unwrap();
                let from = offset.unwrap_or(0).min(hits.len());
                for (k, h) in hits[from..].iter().enumerate() {
                    let r = lua.create_table()?;
                    r.set("path", h.path.as_str())?;
                    r.set("line", h.line)?;
                    r.set("col", h.col)?;
                    r.set("text", h.text.as_str())?;
                    r.set("hl", h.hl.clone())?;
                    items.raw_set(k + 1, r)?;
                }
                t.set("total", hits.len())?;
                t.set("done", done)?;
                t.set("files", job.files.load(Ordering::Relaxed))?;
                t.set("truncated", job.truncated.load(Ordering::Relaxed))?;
            } else {
                t.set("total", 0)?;
                t.set("done", true)?;
                t.set("files", 0)?;
                t.set("truncated", false)?;
            }
            t.set("items", items)?;
            Ok(t)
        })?,
    )?;

    m.set(
        "grep_cancel",
        lua.create_function(|_, id: u64| {
            if let Some(job) = jobs().lock().unwrap().remove(&id) {
                job.cancel.store(true, Ordering::SeqCst);
            }
            Ok(())
        })?,
    )?;

    m.set("version", env!("CARGO_PKG_VERSION"))?;
    Ok(m)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ranges_merge() {
        assert_eq!(char_indices_to_byte_ranges("abcdef", vec![0, 1, 2, 4]), vec![0, 3, 4, 5]);
        assert_eq!(char_indices_to_byte_ranges("äbc", vec![0, 1]), vec![0, 3]);
    }
}
