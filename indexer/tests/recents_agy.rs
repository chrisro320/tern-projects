use serde_json::{json, Value};
use std::{
    io::Write,
    path::{Path, PathBuf},
    process::{Command, Output, Stdio},
};

const BIN: &str = env!("CARGO_BIN_EXE_tern-projects");

fn run_cmd(db: &Path, home: &Path, args: &[&str], request: Option<&Value>) -> Output {
    let mut cmd = Command::new(BIN);
    cmd.env("TERN_PROJECTS_HOME", home)
        .env("PI_CODING_AGENT_DIR", home.join(".omp/agent"))
        .arg("--db")
        .arg(db)
        .args(args)
        .stdin(if request.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let mut child = cmd.spawn().unwrap();
    if let Some(req) = request {
        child
            .stdin
            .take()
            .unwrap()
            .write_all(req.to_string().as_bytes())
            .unwrap();
    }
    child.wait_with_output().unwrap()
}

fn ok_json(db: &Path, home: &Path, args: &[&str]) -> Value {
    let out = run_cmd(db, home, args, None);
    assert!(
        out.status.success(),
        "{args:?} failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).unwrap()
}

fn library(db: &Path, home: &Path, req: Value) -> Value {
    let out = run_cmd(db, home, &["library"], Some(&req));
    assert!(
        out.status.success(),
        "library failed: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    serde_json::from_slice(&out.stdout).unwrap()
}

fn write_omp_session(
    dir: &Path,
    name: &str,
    id: &str,
    cwd: &Path,
    ts_ms: i64,
    title: &str,
    response_ids: &[String],
) -> PathBuf {
    std::fs::create_dir_all(dir).unwrap();
    let path = dir.join(format!("{name}_{id}.jsonl"));
    let mut records = vec![
        json!({"type":"title","v":1,"title":title,"updatedAt":"2026-12-23T00:00:00.000Z"}),
        json!({"type":"session","version":3,"id":id,"cwd":cwd,"timestamp":ts_ms}),
    ];
    for (i, rid) in response_ids.iter().enumerate() {
        records.push(json!({"type":"message","id":format!("m{i}"),"timestamp":ts_ms,"message":{"role":"assistant","content":[{"type":"text","text":"ok"}],"responseId":rid}}));
    }
    records.push(json!({"type":"message","id":"mu","timestamp":ts_ms + 1,"message":{"role":"user","content":[{"type":"text","text":format!("prompt for {title}")}]}}));
    let text = records
        .iter()
        .map(Value::to_string)
        .collect::<Vec<_>>()
        .join("\n")
        + "\n";
    std::fs::write(&path, text).unwrap();
    path
}

fn uuid_n(n: u32) -> String {
    format!("{n:08x}-1111-4222-8333-{n:012x}")
}

struct Ag {
    title: String,
    ts: String,
    workspace_uri: String,
    fts: bool,
}

fn setup_store(home: &Path, entries: &[(String, Ag)]) {
    let store = home.join(".gemini/antigravity-cli");
    std::fs::create_dir_all(store.join("conversations")).unwrap();
    let conn = rusqlite::Connection::open(store.join("conversation_summaries.db")).unwrap();
    conn.execute_batch(
        "CREATE TABLE conversation_summaries(
             conversation_id TEXT PRIMARY KEY, parent_conversation_id TEXT,
             title TEXT, preview TEXT, last_modified_time DATETIME, step_count INTEGER,
             workspace_uris TEXT
         );
         CREATE VIRTUAL TABLE conversations_fts USING fts5(
             conversation_id UNINDEXED, chunk_index UNINDEXED, archived UNINDEXED,
             user_step_byte_offsets UNINDEXED, agent_step_byte_offsets UNINDEXED,
             user_body, agent_body
         );",
    )
    .unwrap();
    for (id, e) in entries {
        std::fs::write(store.join("conversations").join(format!("{id}.db")), []).unwrap();
        conn.execute(
            "INSERT INTO conversation_summaries VALUES (?1, '', ?2, 'preview', ?3, 10, ?4)",
            rusqlite::params![id, e.title, e.ts, json!([e.workspace_uri]).to_string()],
        )
        .unwrap();
        if e.fts {
            conn.execute(
                "INSERT INTO conversations_fts VALUES (?1, 0, 0, CAST('[[0,0]]' AS BLOB), NULL, 'user text', 'assistant text')",
                rusqlite::params![id],
            )
            .unwrap();
        }
    }
}

#[test]
fn recents_dedupes_omp_linked_agy_and_skips_agy_stubs_without_hiding_real_chats() {
    let tmp = tempfile::tempdir().unwrap();
    let home = tmp.path();
    let db = home.join("index.sqlite");
    let cwd = home.join("maps");
    std::fs::create_dir_all(&cwd).unwrap();
    let uri = format!("file://{}", cwd.to_string_lossy().replace(' ', "%20"));

    let omp_dir = home.join(".omp/agent/sessions/fixture-maps");
    let mut entries: Vec<(String, Ag)> = Vec::new();

    for i in 0..6 {
        write_omp_session(
            &omp_dir,
            &format!("s{i}"),
            &format!("00000000-0000-4000-8000-{i:012x}"),
            &cwd,
            1_700_000_000_000 + i as i64 * 10,
            &format!("OMP Chat {i}"),
            &[],
        );
    }

    let mut linked_sub_ids = Vec::new();
    for i in 0..10 {
        let agy_id = uuid_n(100 + i);
        linked_sub_ids.push(agy_id.clone());
        write_omp_session(
            &omp_dir.join("artifact1"),
            &format!("Sub{i}"),
            &format!("11111111-0000-4000-8000-{i:012x}"),
            &cwd,
            2000 + i as i64,
            &format!("Subagent {i}"),
            &[agy_id.clone()],
        );
        entries.push((
            agy_id,
            Ag {
                title: format!("AGY Subagent Review {i}"),
                ts: format!("2026-12-23 20:0{i}:00+00:00"),
                workspace_uri: uri.clone(),
                fts: true,
            },
        ));
    }

    let linked_top_id = uuid_n(300);
    let omp_root_dir = home.join(".omp/agent/sessions");
    write_omp_session(
        &omp_dir,
        "toplinked",
        "22222222-0000-4000-8000-000000000000",
        &cwd,
        1500,
        "OMP Top Linked",
        &[linked_top_id.clone()],
    );
    write_omp_session(
        &omp_root_dir.join("other"),
        "dummy",
        "22222222-0000-4000-8000-000000000001",
        &cwd,
        10,
        "Dummy Other",
        &[],
    );
    entries.push((linked_top_id.clone(), Ag {
            title: "AGY Duplicate Of Top OMP".into(),
            ts: "2026-12-23 21:00:00+00:00".into(),
            workspace_uri: uri.clone(),
            fts: true,
        },
    ));

    let mut stub_ids = Vec::new();
    for i in 0..5 {
        let agy_id = uuid_n(200 + i);
        stub_ids.push(agy_id.clone());
        entries.push((
            agy_id,
            Ag {
                title: format!("ACK Stub {i}"),
                ts: format!("2026-12-23 22:0{i}:00+00:00"),
                workspace_uri: uri.clone(),
                fts: false,
            },
        ));
    }

    let real_agy_id = uuid_n(999);
    entries.push((
        real_agy_id.clone(),
        Ag {
            title: "Standalone AGY CLI Chat".into(),
            ts: "2026-12-23 23:00:00+00:00".into(),
            workspace_uri: uri.clone(),
            fts: true,
        },
    ));

    setup_store(home, &entries);

    ok_json(&db, home, &["index"]);
    let snap = library(
        &db,
        home,
        json!({"op":"snapshot","view":"mine","per":25,"recent":15,"recent_cwd":cwd}),
    );
    let recent = snap["recent"].as_array().unwrap();
    let recent_uids: Vec<&str> = recent.iter().map(|r| r["uid"].as_str().unwrap()).collect();

    for i in 0..6 {
        let expected = format!("omp:00000000-0000-4000-8000-{i:012x}");
        assert!(
            recent_uids.contains(&expected.as_str()),
            "missing {expected} in {recent_uids:?}"
        );
    }
    assert!(
        recent_uids.contains(&format!("agy:{real_agy_id}").as_str()),
        "standalone agy chat missing: {recent_uids:?}"
    );
    for bad in linked_sub_ids.iter().chain(std::iter::once(&linked_top_id)) {
        assert!(
            !recent_uids.contains(&format!("agy:{bad}").as_str()),
            "linked agy {bad} leaked into recents: {recent_uids:?}"
        );
    }
    for bad in &stub_ids {
        assert!(
            !recent_uids.contains(&format!("agy:{bad}").as_str()),
            "stub agy {bad} leaked into recents: {recent_uids:?}"
        );
    }

    let q = ok_json(
        &db,
        home,
        &["query", "--q", "AGY", "--scope", "all", "--limit", "50"],
    );
    let q_uids: Vec<&str> = q["sessions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["uid"].as_str().unwrap())
        .collect();
    assert!(q_uids.contains(&format!("agy:{real_agy_id}").as_str()));
    for bad in linked_sub_ids.iter().chain(std::iter::once(&linked_top_id)) {
        assert!(
            !q_uids.contains(&format!("agy:{bad}").as_str()),
            "linked agy {bad} leaked into query: {q_uids:?}"
        );
    }

    let late_q = ok_json(
        &db,
        home,
        &["query", "--q", "Stub", "--scope", "all", "--limit", "50"],
    );
    let late_uids: Vec<&str> = late_q["sessions"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["uid"].as_str().unwrap())
        .collect();
    assert!(
        late_uids.contains(&format!("agy:{}", stub_ids[0]).as_str()),
        "late-sync agy stub must remain searchable"
    );

    let new_link_target = &real_agy_id;
    write_omp_session(
        &omp_dir,
        "laterlink",
        "33333333-0000-4000-8000-000000000000",
        &cwd,
        5000,
        "Later Linked OMP",
        &[new_link_target.clone()],
    );
    ok_json(&db, home, &["index"]);
    let snap2 = library(
        &db,
        home,
        json!({"op":"snapshot","view":"mine","per":25,"recent":15,"recent_cwd":cwd}),
    );
    let recent2: Vec<&str> = snap2["recent"]
        .as_array()
        .unwrap()
        .iter()
        .map(|r| r["uid"].as_str().unwrap())
        .collect();
    assert!(
        !recent2.contains(&format!("agy:{real_agy_id}").as_str()),
        "incrementally linked agy must leave recents: {recent2:?}"
    );
}
