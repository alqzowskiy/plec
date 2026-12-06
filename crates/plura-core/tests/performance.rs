use std::fs;
use std::path::Path;
use std::time::{Duration, Instant};

use plura_core::{Language, ListQuery, ObjectType, SortKey, Workspace};

const OBJECT_COUNT: usize = 10_000;
const COLD_INDEX_BUDGET: Duration = Duration::from_secs(10);
const QUERY_BUDGET: Duration = Duration::from_millis(100);
const PAGE_SIZE: u32 = 100;

fn write_object(root: &Path, number: usize) {
    let (folder, object_type) = match number % 4 {
        0 => ("Papers", "paper"),
        1 => ("Concepts", "concept"),
        2 => ("Ideas", "idea"),
        _ => ("Directions", "direction"),
    };
    let neighbor = (number + 1) % OBJECT_COUNT;
    let text = format!(
        "---\nid: object-{number}\ntype: {object_type}\ntitle: Object {number}\ntags:\n- tag{}\n- shared\ncreated: 2026-01-01T00:00:00Z\nupdated: 2026-01-01T00:00:00Z\n---\n\n# Object {number}\n\nThis note discusses diversity, homogenization and strategy number{number}.\nIt links to [[Object {neighbor}]] and repeats a few common words for the index.\n",
        number % 50
    );
    fs::write(root.join(folder).join(format!("Object {number}.md")), text).expect("write object");
}

fn fastest_of_three(mut work: impl FnMut()) -> Duration {
    (0..3)
        .map(|_| {
            let started = Instant::now();
            work();
            started.elapsed()
        })
        .min()
        .expect("three runs")
}

#[test]
#[cfg_attr(
    debug_assertions,
    ignore = "timing budgets are checked in release builds"
)]
fn ten_thousand_objects_stay_within_budget() {
    let directory = tempfile::tempdir().expect("tempdir");
    let root = directory.path().join("Vault");
    for folder in ["Papers", "Concepts", "Ideas", "Directions"] {
        fs::create_dir_all(root.join(folder)).expect("mkdir");
    }
    for number in 0..OBJECT_COUNT {
        write_object(&root, number);
    }

    let started = Instant::now();
    let workspace = Workspace::open(&root, Language::English).expect("open");
    let cold_index = started.elapsed();
    let counts = workspace.counts().expect("counts");
    assert_eq!(
        counts.papers + counts.concepts + counts.ideas + counts.directions,
        OBJECT_COUNT as u64
    );
    assert!(
        cold_index < COLD_INDEX_BUDGET,
        "cold indexing took {cold_index:?}"
    );

    let search = fastest_of_three(|| {
        let hits = workspace
            .search("homogenization", &[], PAGE_SIZE)
            .expect("search");
        assert_eq!(hits.len(), PAGE_SIZE as usize);
    });
    let exact = fastest_of_three(|| {
        let hits = workspace
            .search("number4242", &[], PAGE_SIZE)
            .expect("search");
        assert_eq!(hits.len(), 1);
    });
    let list = fastest_of_three(|| {
        let page = workspace
            .list_objects(&ListQuery {
                object_type: Some(ObjectType::Paper),
                tag: Some("shared".into()),
                sort: SortKey::Updated,
                descending: true,
                limit: PAGE_SIZE,
                offset: 1_000,
                ..ListQuery::default()
            })
            .expect("list");
        assert_eq!(page.total, (OBJECT_COUNT / 4) as u64);
        assert_eq!(page.items.len(), PAGE_SIZE as usize);
    });
    let whole_list = fastest_of_three(|| {
        let page = workspace
            .list_objects(&ListQuery {
                object_type: Some(ObjectType::Paper),
                ..ListQuery::default()
            })
            .expect("list");
        assert_eq!(page.items.len(), OBJECT_COUNT / 4);
    });
    let backlinks = fastest_of_three(|| {
        let detail = workspace.get_object("object-777").expect("get");
        assert_eq!(detail.backlinks.len(), 1);
    });
    println!(
        "cold index {cold_index:?}, search {search:?}, exact search {exact:?}, list page {list:?}, whole type list {whole_list:?}, object with backlinks {backlinks:?}"
    );
    for (name, elapsed) in [
        ("search", search),
        ("exact search", exact),
        ("list page", list),
        ("whole type list", whole_list),
        ("object with backlinks", backlinks),
    ] {
        assert!(elapsed < QUERY_BUDGET, "{name} took {elapsed:?}");
    }

    drop(workspace);
    let started = Instant::now();
    let reopened = Workspace::open(&root, Language::English).expect("reopen");
    let warm_open = started.elapsed();
    println!("warm open {warm_open:?}");
    assert!(warm_open < COLD_INDEX_BUDGET);
    assert_eq!(reopened.counts().expect("counts"), counts);
}
