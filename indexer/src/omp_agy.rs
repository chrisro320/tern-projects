use anyhow::Result;
use rusqlite::{params, Connection};
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

const CHUNK_SIZE: usize = 256 * 1024;
const OVERLAP: usize = 128;
const NEEDLE: &[u8] = b"\"responseId\"";

fn ensure_tables(conn: &Connection) -> Result<()> {
    conn.execute_batch(
		"CREATE TABLE IF NOT EXISTS omp_agy_files(path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime_ms INTEGER NOT NULL);
		 CREATE TABLE IF NOT EXISTS omp_agy_file_ids(path TEXT NOT NULL, agy_id TEXT NOT NULL, PRIMARY KEY(path, agy_id));",
	)?;
    Ok(())
}

fn is_hex(b: u8) -> bool {
    b.is_ascii_hexdigit()
}

fn is_uuid_shape(bytes: &[u8]) -> bool {
    if bytes.len() != 36 {
        return false;
    }
    for (i, &b) in bytes.iter().enumerate() {
        if matches!(i, 8 | 13 | 18 | 23) {
            if b != b'-' {
                return false;
            }
        } else if !is_hex(b) {
            return false;
        }
    }
    true
}

fn collect_from_buffer(buf: &[u8], out: &mut BTreeSet<String>) {
    let mut pos = 0;
    while pos + NEEDLE.len() <= buf.len() {
        let next = match buf[pos..].iter().position(|&b| b == b'"') {
            Some(rel) => pos + rel,
            None => break,
        };
        if next + NEEDLE.len() > buf.len() {
            break;
        }
        if &buf[next..next + NEEDLE.len()] != NEEDLE {
            pos = next + 1;
            continue;
        }
        let mut i = next + NEEDLE.len();
        let mut spaces = 0;
        while i < buf.len() && (buf[i] == b' ' || buf[i] == b'\t') && spaces < 8 {
            i += 1;
            spaces += 1;
        }
        if i >= buf.len() || buf[i] != b':' {
            pos = next + NEEDLE.len();
            continue;
        }
        i += 1;
        spaces = 0;
        while i < buf.len() && (buf[i] == b' ' || buf[i] == b'\t') && spaces < 8 {
            i += 1;
            spaces += 1;
        }
        if i >= buf.len() || buf[i] != b'"' {
            pos = next + NEEDLE.len();
            continue;
        }
        i += 1;
        if i + 36 <= buf.len() && is_uuid_shape(&buf[i..i + 36]) {
            let mut s = String::with_capacity(36);
            for &b in &buf[i..i + 36] {
                s.push(b.to_ascii_lowercase() as char);
            }
            out.insert(s);
            pos = i + 36;
        } else {
            pos = i;
        }
    }
}

fn extract_ids_from_file(path: &Path) -> Result<BTreeSet<String>> {
    let mut out = BTreeSet::new();
    let file = fs::File::open(path)?;
    let mut reader = std::io::BufReader::with_capacity(CHUNK_SIZE, file);
    let mut carry: Vec<u8> = Vec::with_capacity(OVERLAP);
    let mut chunk = vec![0u8; CHUNK_SIZE];
    loop {
        let n = read_full_or_partial(&mut reader, &mut chunk)?;
        if n == 0 {
            break;
        }
        let mut window = Vec::with_capacity(carry.len() + n);
        window.extend_from_slice(&carry);
        window.extend_from_slice(&chunk[..n]);
        collect_from_buffer(&window, &mut out);
        let keep = window.len().min(OVERLAP);
        carry.clear();
        carry.extend_from_slice(&window[window.len() - keep..]);
        if n < CHUNK_SIZE {
            break;
        }
    }
    Ok(out)
}

fn read_full_or_partial<R: Read>(reader: &mut R, buf: &mut [u8]) -> Result<usize> {
    let mut filled = 0;
    while filled < buf.len() {
        let n = reader.read(&mut buf[filled..])?;
        if n == 0 {
            break;
        }
        filled += n;
    }
    Ok(filled)
}

fn collect_jsonl_files(root: &Path) -> BTreeMap<String, (i64, i64)> {
    let mut map = BTreeMap::new();
    if !root.is_dir() {
        return map;
    }
    let mut stack: Vec<PathBuf> = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(e) => e,
            Err(_) => continue,
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            if name.to_string_lossy().starts_with('.') {
                continue;
            }
            let p = entry.path();
            let ft = match entry.file_type() {
                Ok(t) => t,
                Err(_) => continue,
            };
            if ft.is_dir() {
                stack.push(p);
                continue;
            }
            if !ft.is_file() || p.extension().map(|e| e != "jsonl").unwrap_or(true) {
                continue;
            }
            let meta = match entry.metadata() {
                Ok(m) => m,
                Err(_) => continue,
            };
            let mtime = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            map.insert(p.to_string_lossy().into_owned(), (meta.len() as i64, mtime));
        }
    }
    map
}

pub fn refresh(conn: &Connection, home: &Path) -> Result<usize> {
    ensure_tables(conn)?;
    let root = home.join(".omp/agent/sessions");
    let disk_files = collect_jsonl_files(&root);
    let mut cached: HashMap<String, (i64, i64)> = HashMap::new();
    {
        let mut stmt = conn.prepare("SELECT path, size, mtime_ms FROM omp_agy_files")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                (r.get::<_, i64>(1)?, r.get::<_, i64>(2)?),
            ))
        })?;
        for row in rows {
            let (p, meta) = row?;
            cached.insert(p, meta);
        }
    }
    let mut changed = Vec::new();
    for (p, &(size, mtime)) in &disk_files {
        if cached
            .get(p)
            .map(|m| m.0 != size || m.1 != mtime)
            .unwrap_or(true)
        {
            let ids = extract_ids_from_file(Path::new(p))?;
            changed.push((p.clone(), size, mtime, ids));
        }
    }
    let mut removed: Vec<String> = Vec::new();
    for p in cached.keys() {
        if !disk_files.contains_key(p) {
            removed.push(p.clone());
        }
    }
    if !changed.is_empty() || !removed.is_empty() {
        let tx = conn.unchecked_transaction()?;
        {
            let mut del_ids = tx.prepare("DELETE FROM omp_agy_file_ids WHERE path=?1")?;
            let mut del_file = tx.prepare("DELETE FROM omp_agy_files WHERE path=?1")?;
            for p in &removed {
                del_ids.execute(params![p])?;
                del_file.execute(params![p])?;
            }
            let mut ins_ids =
                tx.prepare("INSERT OR IGNORE INTO omp_agy_file_ids(path, agy_id) VALUES(?1, ?2)")?;
            let mut ups_file = tx.prepare(
                "INSERT INTO omp_agy_files(path, size, mtime_ms) VALUES(?1, ?2, ?3)
				 ON CONFLICT(path) DO UPDATE SET size=excluded.size, mtime_ms=excluded.mtime_ms",
            )?;
            for (p, size, mtime, ids) in &changed {
                del_ids.execute(params![p])?;
                for id in ids {
                    ins_ids.execute(params![p, id])?;
                }
                ups_file.execute(params![p, size, mtime])?;
            }
        }
        tx.commit()?;
    }
    let count: i64 = conn.query_row(
        "SELECT COUNT(DISTINCT agy_id) FROM omp_agy_file_ids",
        [],
        |r| r.get(0),
    )?;
    Ok(count as usize)
}

pub fn sync_temp_exclusions(conn: &Connection) -> Result<()> {
    ensure_tables(conn)?;
    conn.execute_batch(
        "CREATE TEMP TABLE IF NOT EXISTS omp_hidden_agy_uids(uid TEXT PRIMARY KEY);
		 DELETE FROM temp.omp_hidden_agy_uids;",
    )?;
    conn.execute_batch(
        "INSERT OR IGNORE INTO temp.omp_hidden_agy_uids(uid)
		 SELECT DISTINCT 'agy:' || agy_id FROM omp_agy_file_ids;",
    )?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static COUNTER: AtomicU64 = AtomicU64::new(0);
            let n = COUNTER.fetch_add(1, Ordering::Relaxed);
            let p = std::env::temp_dir().join(format!("omp-agy-test-{}-{}", std::process::id(), n));
            let _ = fs::remove_dir_all(&p);
            fs::create_dir_all(&p).unwrap();
            TempDir(p)
        }
        fn path(&self) -> &Path {
            &self.0
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn write_file(home: &Path, rel: &str, bytes: &[u8]) -> PathBuf {
        let p = home.join(".omp/agent/sessions").join(rel);
        fs::create_dir_all(p.parent().unwrap()).unwrap();
        fs::write(&p, bytes).unwrap();
        p
    }

    #[test]
    fn extracts_across_boundaries_and_validates_shape() {
        let tmp = TempDir::new();
        let u1 = "646af1ef-6b3f-4fb1-8040-1840a72bf9c6";
        let u2 = "ABCDEF01-2345-6789-ABCD-EF0123456789";
        let u3 = "11111111-2222-3333-4444-555555555555";
        let mut data = Vec::new();
        data.extend_from_slice(format!("{{\"responseId\":\"{}\",\"x\":1}}\n", u1).as_bytes());
        data.extend_from_slice(format!("{{ \"responseId\" : \t\"{}\" }}\n", u2).as_bytes());
        data.extend_from_slice(b"{\"responseId\":\"not-a-uuid\"}\n");
        data.extend_from_slice(b"{\"responseId\":\"11111111-2222-3333-4444-55555555555z\"}\n");
        let boundary = CHUNK_SIZE;
        while data.len() < boundary - 15 {
            data.push(b'a');
        }
        data.extend_from_slice(format!("\"responseId\":\"{}\"\n", u3).as_bytes());
        while data.len() < boundary * 2 - 2 {
            data.push(b'b');
        }
        data.extend_from_slice(format!("\"responseId\" : \"{}\"\n", u1.to_uppercase()).as_bytes());
        write_file(tmp.path(), "cwd1/2026_test.jsonl", &data);

        let conn = Connection::open_in_memory().unwrap();
        let n = refresh(&conn, tmp.path()).unwrap();
        assert_eq!(n, 3);
        let mut got: Vec<String> = Vec::new();
        let mut stmt = conn
            .prepare("SELECT DISTINCT agy_id FROM omp_agy_file_ids ORDER BY agy_id")
            .unwrap();
        let rows = stmt.query_map([], |r| r.get::<_, String>(0)).unwrap();
        for r in rows {
            got.push(r.unwrap());
        }
        got.sort();
        let mut expected = vec![u1.to_string(), u2.to_lowercase(), u3.to_string()];
        expected.sort();
        assert_eq!(got, expected);
    }

    #[test]
    fn incremental_updates_and_removed_files_and_temp_table() {
        let tmp = TempDir::new();
        let u1 = "aaaaaaaa-1111-2222-3333-bbbbbbbbbbbb";
        let u2 = "cccccccc-1111-2222-3333-dddddddddddd";
        let u3 = "eeeeeeee-1111-2222-3333-ffffffffffff";
        write_file(
            tmp.path(),
            "cwd1/a.jsonl",
            format!("\"responseId\":\"{}\"", u1).as_bytes(),
        );
        let b_path = write_file(
            tmp.path(),
            "cwd1/parent_dir/b.jsonl",
            format!("\"responseId\":\"{}\"", u2).as_bytes(),
        );
        let c_path = write_file(
            tmp.path(),
            "cwd2/c.jsonl",
            format!("\"responseId\":\"{}\"", u3).as_bytes(),
        );
        write_file(
            tmp.path(),
            "cwd1/.hidden.jsonl",
            b"\"responseId\":\"99999999-1111-2222-3333-ffffffffffff\"",
        );
        write_file(
            tmp.path(),
            "cwd1/notes.txt",
            b"\"responseId\":\"88888888-1111-2222-3333-ffffffffffff\"",
        );

        let conn = Connection::open_in_memory().unwrap();
        assert_eq!(refresh(&conn, tmp.path()).unwrap(), 3);
        sync_temp_exclusions(&conn).unwrap();
        let hidden: i64 = conn
            .query_row("SELECT COUNT(*) FROM temp.omp_hidden_agy_uids", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(hidden, 3);

        fs::remove_file(&c_path).unwrap();
        fs::write(
            &b_path,
            format!("\"responseId\":\"{}\",\"longer\":true", u2),
        )
        .unwrap();
        assert_eq!(refresh(&conn, tmp.path()).unwrap(), 2);
        let before_changes = conn.total_changes();
        assert_eq!(refresh(&conn, tmp.path()).unwrap(), 2);
        assert_eq!(conn.total_changes(), before_changes);
        let missing: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM omp_agy_file_ids WHERE agy_id=?1",
                params![u3],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(missing, 0);
        sync_temp_exclusions(&conn).unwrap();
        let hidden_after: i64 = conn
            .query_row("SELECT COUNT(*) FROM temp.omp_hidden_agy_uids", [], |r| {
                r.get(0)
            })
            .unwrap();
        assert_eq!(hidden_after, 2);
        let gone_files: i64 = conn
            .query_row(
                "SELECT COUNT(*) FROM omp_agy_files WHERE path=?1",
                params![c_path.to_string_lossy().as_ref()],
                |r| r.get(0),
            )
            .unwrap();
        assert_eq!(gone_files, 0);
    }
}
