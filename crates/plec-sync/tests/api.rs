use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};

use plec_core::vault::revision_of;
use plec_sync::SyncError;
use plec_sync::api::{
    Api, Invitation, Member, SharedSpace, Team, TeamInvitation, TeamRef, Tokens, User,
};
use plec_sync::doc::AttachmentEntry;
use plec_sync::fake_server::{FakeServer, FakeTeam};

#[derive(Clone, Debug)]
struct Recorded {
    method: String,
    path: String,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

struct Reply {
    status: u16,
    content_type: &'static str,
    body: Vec<u8>,
}

fn json(status: u16, body: &str) -> Reply {
    Reply {
        status,
        content_type: "application/json",
        body: body.as_bytes().to_vec(),
    }
}

fn bytes(body: &[u8]) -> Reply {
    Reply {
        status: 200,
        content_type: "application/octet-stream",
        body: body.to_vec(),
    }
}

struct Scripted {
    url: String,
    recorded: Arc<Mutex<Vec<Recorded>>>,
    thread: Option<JoinHandle<()>>,
}

impl Scripted {
    fn start(replies: impl FnOnce(&str) -> Vec<Reply>) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind");
        let url = format!(
            "http://127.0.0.1:{}",
            listener.local_addr().expect("addr").port()
        );
        let replies = replies(&url);
        let recorded = Arc::new(Mutex::new(Vec::new()));
        let thread = {
            let recorded = recorded.clone();
            thread::spawn(move || {
                for reply in replies {
                    let Ok((stream, _)) = listener.accept() else {
                        return;
                    };
                    let mut reader = BufReader::new(stream.try_clone().expect("clone"));
                    let mut request_line = String::new();
                    reader.read_line(&mut request_line).expect("request line");
                    let mut parts = request_line.split_whitespace();
                    let method = parts.next().unwrap_or_default().to_owned();
                    let path = parts.next().unwrap_or_default().to_owned();
                    let mut headers = HashMap::new();
                    loop {
                        let mut line = String::new();
                        reader.read_line(&mut line).expect("header");
                        let line = line.trim_end();
                        if line.is_empty() {
                            break;
                        }
                        if let Some((name, value)) = line.split_once(':') {
                            headers.insert(name.trim().to_lowercase(), value.trim().to_owned());
                        }
                    }
                    let length: usize = headers
                        .get("content-length")
                        .and_then(|value| value.parse().ok())
                        .unwrap_or(0);
                    let mut body = vec![0u8; length];
                    reader.read_exact(&mut body).expect("body");
                    recorded.lock().expect("recorded").push(Recorded {
                        method,
                        path,
                        headers,
                        body,
                    });
                    let mut stream = stream;
                    let head = format!(
                        "HTTP/1.1 {} Reply\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        reply.status,
                        reply.content_type,
                        reply.body.len()
                    );
                    stream.write_all(head.as_bytes()).expect("head");
                    stream.write_all(&reply.body).expect("body");
                    stream.flush().expect("flush");
                }
            })
        };
        Self {
            url,
            recorded,
            thread: Some(thread),
        }
    }

    fn api(&self) -> Api {
        Api {
            server: format!("{}/", self.url),
        }
    }

    fn requests(mut self) -> Vec<Recorded> {
        if let Some(thread) = self.thread.take() {
            thread.join().expect("server thread");
        }
        self.recorded.lock().expect("recorded").clone()
    }
}

fn body_json(request: &Recorded) -> serde_json::Value {
    serde_json::from_slice(&request.body).expect("json body")
}

const USER: &str =
    r#"{"id":"user_1","name":"Ann Lee","email":"ann@example.test","image_url":null}"#;

fn tokens_json() -> String {
    format!(r#"{{"access_token":"access-1","refresh_token":"refresh-1","user":{USER}}}"#)
}

fn ann() -> User {
    User {
        id: "user_1".to_owned(),
        name: "Ann Lee".to_owned(),
        email: "ann@example.test".to_owned(),
        image_url: None,
    }
}

#[test]
fn browser_addresses_are_built_from_the_server() {
    let api = Api {
        server: "https://sync.example.test/".to_owned(),
    };
    assert_eq!(
        api.sign_in_url("a b&c"),
        "https://sync.example.test/app/signin?state=a%20b%26c"
    );
    assert_eq!(api.team_page_url(), "https://sync.example.test/team");
}

#[test]
fn a_sign_in_code_is_exchanged_and_tokens_are_refreshed() {
    let server = Scripted::start(|_| vec![json(200, &tokens_json()), json(200, &tokens_json())]);
    let api = server.api();
    let expected = Tokens {
        access_token: "access-1".to_owned(),
        refresh_token: "refresh-1".to_owned(),
        user: ann(),
    };
    assert_eq!(api.exchange("code-123").expect("exchange"), expected);
    assert_eq!(api.refresh("refresh-0").expect("refresh"), expected);
    let requests = server.requests();
    assert_eq!(requests[0].method, "POST");
    assert_eq!(requests[0].path, "/api/auth/exchange");
    assert_eq!(
        requests[0].headers.get("content-type").map(String::as_str),
        Some("application/json")
    );
    assert_eq!(body_json(&requests[0])["code"], "code-123");
    assert_eq!(requests[1].path, "/api/auth/refresh");
    assert_eq!(body_json(&requests[1])["refresh_token"], "refresh-0");
    assert!(!requests[1].headers.contains_key("authorization"));
}

#[test]
fn signing_out_sends_the_access_token() {
    let server = Scripted::start(|_| vec![json(200, r#"{"ok":true}"#)]);
    server.api().sign_out("access-9").expect("sign out");
    let requests = server.requests();
    assert_eq!(requests[0].method, "POST");
    assert_eq!(requests[0].path, "/api/auth/signout");
    assert_eq!(
        requests[0].headers.get("authorization").map(String::as_str),
        Some("Bearer access-9")
    );
}

#[test]
fn the_user_teams_spaces_and_members_are_read() {
    let me = format!(
        r#"{{"user":{USER},"teams":[{{"id":"org_1","name":"Lab","role":"org:admin"}},{{"id":"org_2","name":"Club","role":"org:member"}}]}}"#
    );
    let space = r#"{"id":"space-1","name":"Research","team":{"id":"org_1","name":"Lab","role":"org:admin"},"member_count":3}"#;
    let spaces = format!("[{space}]");
    let members = r#"[{"user_id":"user_1","name":"Ann Lee","image_url":"https://img.example.test/a.png","role":"org:admin"},{"user_id":"user_2","name":"Bob","image_url":null,"role":"org:member"}]"#;
    let server = Scripted::start(|_| {
        vec![
            json(200, &me),
            json(200, &spaces),
            json(200, space),
            json(200, members),
        ]
    });
    let api = server.api();
    let lab = Team {
        id: "org_1".to_owned(),
        name: "Lab".to_owned(),
        role: "org:admin".to_owned(),
    };
    let (user, teams) = api.me("access-1").expect("me");
    assert_eq!(user, ann());
    assert_eq!(teams.len(), 2);
    assert_eq!(teams[0], lab);
    let research = SharedSpace {
        id: "space-1".to_owned(),
        name: "Research".to_owned(),
        team: lab,
        member_count: 3,
    };
    assert_eq!(
        api.spaces("access-1").expect("spaces"),
        vec![research.clone()]
    );
    assert_eq!(
        api.create_space("access-1", "org_1", "Research")
            .expect("create"),
        research
    );
    assert_eq!(
        api.members("access-1", "space-1").expect("members"),
        vec![
            Member {
                user_id: "user_1".to_owned(),
                name: "Ann Lee".to_owned(),
                email: None,
                image_url: Some("https://img.example.test/a.png".to_owned()),
                role: "org:admin".to_owned(),
            },
            Member {
                user_id: "user_2".to_owned(),
                name: "Bob".to_owned(),
                email: None,
                image_url: None,
                role: "org:member".to_owned(),
            },
        ]
    );
    let requests = server.requests();
    let routes: Vec<(String, String)> = requests
        .iter()
        .map(|request| (request.method.clone(), request.path.clone()))
        .collect();
    assert_eq!(
        routes,
        vec![
            ("GET".to_owned(), "/api/me".to_owned()),
            ("GET".to_owned(), "/api/spaces".to_owned()),
            ("POST".to_owned(), "/api/spaces".to_owned()),
            ("GET".to_owned(), "/api/spaces/space-1/members".to_owned()),
        ]
    );
    assert!(requests.iter().all(|request| {
        request
            .headers
            .get("authorization")
            .is_some_and(|value| value == "Bearer access-1")
    }));
    let created = body_json(&requests[2]);
    assert_eq!(created["org_id"], "org_1");
    assert_eq!(created["name"], "Research");
}

#[test]
fn server_errors_are_reported() {
    let server = Scripted::start(|_| {
        vec![
            json(401, r#"{"error":"unauthorized"}"#),
            json(403, r#"{"error":"not a member"}"#),
            json(413, r#"{"error":"the space is over its quota"}"#),
            json(200, "not json"),
        ]
    });
    let api = server.api();
    assert_eq!(api.me("old"), Err(SyncError::Unauthorized));
    assert_eq!(
        api.members("access", "space-1"),
        Err(SyncError::Http {
            status: 403,
            message: "not a member".to_owned()
        })
    );
    assert_eq!(
        api.create_space("access", "org", "Big"),
        Err(SyncError::Http {
            status: 413,
            message: "the space is over its quota".to_owned()
        })
    );
    assert!(matches!(api.spaces("access"), Err(SyncError::Parse(_))));
    assert_eq!(server.requests().len(), 4);
}

#[test]
fn a_space_is_deleted_with_the_access_token() {
    let server = Scripted::start(|_| {
        vec![
            json(204, ""),
            json(401, r#"{"error":"unauthorized"}"#),
            json(
                403,
                r#"{"error":"only the creator or an admin can delete"}"#,
            ),
            json(404, r#"{"error":"not found"}"#),
        ]
    });
    let api = server.api();
    assert_eq!(api.delete_space("access-1", "space 1"), Ok(()));
    assert_eq!(
        api.delete_space("old", "space-1"),
        Err(SyncError::Unauthorized)
    );
    assert_eq!(
        api.delete_space("access-1", "space-1"),
        Err(SyncError::Http {
            status: 403,
            message: "only the creator or an admin can delete".to_owned()
        })
    );
    assert_eq!(
        api.delete_space("access-1", "space-2"),
        Err(SyncError::Http {
            status: 404,
            message: "not found".to_owned()
        })
    );
    let requests = server.requests();
    assert_eq!(requests[0].method, "DELETE");
    assert_eq!(requests[0].path, "/api/spaces/space%201");
    assert_eq!(
        requests[0].headers.get("authorization").map(String::as_str),
        Some("Bearer access-1")
    );
    assert_eq!(requests[3].path, "/api/spaces/space-2");
}

#[test]
fn the_fake_server_lets_only_the_creator_or_an_admin_delete_a_space() {
    let server = FakeServer::start();
    let lab = |role: &str| FakeTeam {
        id: "org_lab".to_owned(),
        name: "Lab".to_owned(),
        role: role.to_owned(),
    };
    server.add_team("ada", lab("org:member"));
    server.add_team("bob", lab("org:member"));
    server.add_team("cy", lab("org:admin"));
    let api = Api {
        server: server.url(),
    };
    let first = api
        .create_space("token-ada", "org_lab", "First")
        .expect("first");
    let second = api
        .create_space("token-ada", "org_lab", "Second")
        .expect("second");
    let status = |result: Result<(), SyncError>| match result {
        Ok(()) => 204,
        Err(SyncError::Unauthorized) => 401,
        Err(SyncError::Http { status, .. }) => status,
        Err(other) => panic!("unexpected {other:?}"),
    };
    assert_eq!(status(api.delete_space("not-a-token", &first.id)), 401);
    assert_eq!(status(api.delete_space("token-bob", &first.id)), 403);
    assert_eq!(status(api.delete_space("token-eve", &first.id)), 404);
    assert_eq!(status(api.delete_space("token-ada", "missing")), 404);
    assert_eq!(
        server.space_ids(),
        vec![first.id.clone(), second.id.clone()]
    );
    assert_eq!(status(api.delete_space("token-ada", &first.id)), 204);
    assert_eq!(status(api.delete_space("token-cy", &second.id)), 204);
    assert!(server.space_ids().is_empty());
    assert_eq!(status(api.delete_space("token-ada", &first.id)), 404);
}

#[test]
fn an_attachment_already_on_the_server_is_not_uploaded_again() {
    let directory = tempfile::tempdir().expect("tempdir");
    let file = directory.path().join("paper.pdf");
    let content = b"%PDF-1.7 shared bytes".to_vec();
    fs::write(&file, &content).expect("file");
    let server = Scripted::start(|_| vec![json(200, r#"{"exists":true}"#)]);
    let entry = server
        .api()
        .upload_attachment("access-1", "space-1", &file)
        .expect("upload");
    assert_eq!(
        entry,
        AttachmentEntry {
            sha256: revision_of(&content),
            size: content.len() as u64,
        }
    );
    let requests = server.requests();
    assert_eq!(requests.len(), 1);
    assert_eq!(requests[0].path, "/api/spaces/space-1/attachments");
    let body = body_json(&requests[0]);
    assert_eq!(body["sha256"], revision_of(&content));
    assert_eq!(body["size"], content.len());
    assert_eq!(body["content_type"], "application/pdf");
}

#[test]
fn a_new_attachment_is_put_to_the_upload_address() {
    let directory = tempfile::tempdir().expect("tempdir");
    let file = directory.path().join("figure.png");
    let content: Vec<u8> = (0..70_000u32).map(|index| (index % 251) as u8).collect();
    fs::write(&file, &content).expect("file");
    let server = Scripted::start(|url| {
        vec![
            json(
                200,
                &format!(r#"{{"upload_url":"{url}/blob/upload?signature=x"}}"#),
            ),
            json(200, "{}"),
        ]
    });
    server
        .api()
        .upload_attachment("access-1", "space-1", &file)
        .expect("upload");
    let requests = server.requests();
    assert_eq!(requests[1].method, "PUT");
    assert_eq!(requests[1].path, "/blob/upload?signature=x");
    assert_eq!(
        requests[1].headers.get("content-type").map(String::as_str),
        Some("image/png")
    );
    assert!(!requests[1].headers.contains_key("authorization"));
    assert_eq!(requests[1].body, content);
}

#[test]
fn a_downloaded_attachment_is_verified_before_it_is_kept() {
    let content = b"%PDF-1.7 downloaded".to_vec();
    let sha = revision_of(&content);
    let directory = tempfile::tempdir().expect("tempdir");
    let destination = directory.path().join("Attachments").join("paper.pdf");
    let server = Scripted::start(|url| {
        vec![
            json(200, &format!(r#"{{"url":"{url}/blob/good"}}"#)),
            bytes(&content),
            json(200, &format!(r#"{{"url":"{url}/blob/bad"}}"#)),
            bytes(b"tampered"),
        ]
    });
    let api = server.api();
    api.download_attachment("access-1", "space-1", &sha, &destination)
        .expect("download");
    assert_eq!(fs::read(&destination).expect("kept"), content);
    let other = directory.path().join("Attachments").join("other.pdf");
    let refused = api.download_attachment("access-1", "space-1", &sha, &other);
    assert!(
        matches!(refused, Err(SyncError::Document(_))),
        "{refused:?}"
    );
    assert!(!other.exists());
    let names: Vec<String> = fs::read_dir(directory.path().join("Attachments"))
        .expect("folder")
        .filter_map(Result::ok)
        .map(|entry| entry.file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(names, vec!["paper.pdf".to_owned()]);
    let requests = server.requests();
    assert_eq!(
        requests[0].path,
        format!("/api/spaces/space-1/attachments/{sha}")
    );
    assert_eq!(
        requests[0].headers.get("authorization").map(String::as_str),
        Some("Bearer access-1")
    );
    assert_eq!(requests[1].path, "/blob/good");
    assert!(!requests[1].headers.contains_key("authorization"));
}

fn routes(requests: &[Recorded]) -> Vec<(String, String)> {
    requests
        .iter()
        .map(|request| (request.method.clone(), request.path.clone()))
        .collect()
}

fn route(method: &str, path: &str) -> (String, String) {
    (method.to_owned(), path.to_owned())
}

#[test]
fn team_calls_use_the_server_routes_and_shapes() {
    let lab = r#"{"id":"org_1","name":"Lab","role":"org:admin"}"#;
    let invitation = r#"[{"id":"inv 1","team":{"id":"org_1","name":"Lab"},"email":"ann@example.test","role":"org:member","inviter_name":"Bo","created_at":1765400000000}]"#;
    let members = r#"[{"user_id":"user_1","name":"Ann Lee","email":"ann@example.test","image_url":null,"role":"org:admin"}]"#;
    let pending =
        r#"[{"id":"orginv_1","email":"cy@example.test","role":"org:admin","created_at":7}]"#;
    let server = Scripted::start(|_| {
        vec![
            json(200, lab),
            json(200, invitation),
            json(200, lab),
            json(204, ""),
            json(200, members),
            json(204, ""),
            json(204, ""),
            json(200, pending),
            json(200, pending),
            json(200, pending),
            json(204, ""),
        ]
    });
    let api = server.api();
    let team = Team {
        id: "org_1".to_owned(),
        name: "Lab".to_owned(),
        role: "org:admin".to_owned(),
    };
    assert_eq!(api.create_team("access-1", "Lab").expect("create"), team);
    assert_eq!(
        api.invitations("access-1").expect("invitations"),
        vec![Invitation {
            id: "inv 1".to_owned(),
            team: TeamRef {
                id: "org_1".to_owned(),
                name: "Lab".to_owned(),
            },
            email: "ann@example.test".to_owned(),
            role: "org:member".to_owned(),
            inviter_name: Some("Bo".to_owned()),
            created_at: 1_765_400_000_000,
        }]
    );
    assert_eq!(
        api.accept_invitation("access-1", "inv 1").expect("accept"),
        team
    );
    api.decline_invitation("access-1", "inv 1")
        .expect("decline");
    assert_eq!(
        api.team_members("access-1", "org_1").expect("members"),
        vec![Member {
            user_id: "user_1".to_owned(),
            name: "Ann Lee".to_owned(),
            email: Some("ann@example.test".to_owned()),
            image_url: None,
            role: "org:admin".to_owned(),
        }]
    );
    api.remove_member("access-1", "org_1", "user_2")
        .expect("remove");
    api.leave_team("access-1", "org_1").expect("leave");
    let cy = TeamInvitation {
        id: "orginv_1".to_owned(),
        email: "cy@example.test".to_owned(),
        role: "org:admin".to_owned(),
        created_at: 7,
    };
    assert_eq!(
        api.team_invitations("access-1", "org_1").expect("pending"),
        vec![cy.clone()]
    );
    let emails = vec!["cy@example.test".to_owned()];
    assert_eq!(
        api.invite("access-1", "org_1", &emails, None)
            .expect("invite"),
        vec![cy.clone()]
    );
    assert_eq!(
        api.invite("access-1", "org_1", &emails, Some("org:admin"))
            .expect("invite an admin"),
        vec![cy]
    );
    api.revoke_invitation("access-1", "org_1", "orginv_1")
        .expect("revoke");
    let requests = server.requests();
    assert_eq!(
        routes(&requests),
        vec![
            route("POST", "/api/teams"),
            route("GET", "/api/invitations"),
            route("POST", "/api/invitations/inv%201/accept"),
            route("POST", "/api/invitations/inv%201/decline"),
            route("GET", "/api/teams/org_1/members"),
            route("DELETE", "/api/teams/org_1/members/user_2"),
            route("POST", "/api/teams/org_1/leave"),
            route("GET", "/api/teams/org_1/invitations"),
            route("POST", "/api/teams/org_1/invitations"),
            route("POST", "/api/teams/org_1/invitations"),
            route("DELETE", "/api/teams/org_1/invitations/orginv_1"),
        ]
    );
    assert!(requests.iter().all(|request| {
        request
            .headers
            .get("authorization")
            .is_some_and(|value| value == "Bearer access-1")
    }));
    assert_eq!(
        body_json(&requests[0]),
        serde_json::json!({ "name": "Lab" })
    );
    assert_eq!(
        body_json(&requests[8]),
        serde_json::json!({ "emails": ["cy@example.test"] })
    );
    assert_eq!(
        body_json(&requests[9]),
        serde_json::json!({ "emails": ["cy@example.test"], "role": "org:admin" })
    );
}

fn status_of<T: std::fmt::Debug>(result: Result<T, SyncError>) -> u16 {
    match result {
        Ok(_) => 200,
        Err(SyncError::Unauthorized) => 401,
        Err(SyncError::Http { status, .. }) => status,
        Err(other) => panic!("unexpected {other:?}"),
    }
}

#[test]
fn the_fake_server_creates_teams_and_handles_invitations() {
    let server = FakeServer::start();
    let api = Api {
        server: server.url(),
    };
    let lab = api.create_team("token-ada", "  Lab ").expect("create");
    assert_eq!(lab.name, "Lab");
    assert_eq!(lab.role, "org:admin");
    assert_eq!(api.me("token-ada").expect("me").1, vec![lab.clone()]);
    assert_eq!(status_of(api.create_team("token-ada", " ")), 400);

    let emails = vec!["Bob@example.com".to_owned(), "cy@example.com".to_owned()];
    let invited = api
        .invite("token-ada", &lab.id, &emails, None)
        .expect("invite");
    let sent: Vec<(&str, &str)> = invited
        .iter()
        .map(|invitation| (invitation.email.as_str(), invitation.role.as_str()))
        .collect();
    assert_eq!(
        sent,
        vec![
            ("bob@example.com", "org:member"),
            ("cy@example.com", "org:member")
        ]
    );
    assert_eq!(
        status_of(api.invite("token-bob", &lab.id, &emails, None)),
        403
    );
    let ada = vec!["ada@example.com".to_owned()];
    assert_eq!(status_of(api.invite("token-ada", &lab.id, &ada, None)), 409);
    let nobody = vec!["nobody".to_owned()];
    assert_eq!(
        status_of(api.invite("token-ada", &lab.id, &nobody, None)),
        400
    );
    assert_eq!(
        api.team_invitations("token-ada", &lab.id)
            .expect("pending")
            .len(),
        2
    );
    assert_eq!(status_of(api.team_invitations("token-bob", &lab.id)), 403);

    let for_bob = api.invitations("token-bob").expect("bob's invitations");
    assert_eq!(for_bob.len(), 1);
    assert_eq!(
        for_bob[0].team,
        TeamRef {
            id: lab.id.clone(),
            name: "Lab".to_owned()
        }
    );
    assert_eq!(for_bob[0].inviter_name.as_deref(), Some("Ada"));
    assert_eq!(
        status_of(api.accept_invitation("token-eve", &for_bob[0].id)),
        404
    );
    let joined = api
        .accept_invitation("token-bob", &for_bob[0].id)
        .expect("accept");
    assert_eq!(joined.role, "org:member");
    assert!(api.invitations("token-bob").expect("none left").is_empty());
    assert_eq!(api.me("token-bob").expect("bob").1, vec![joined]);

    let for_cy = api.invitations("token-cy").expect("cy's invitations");
    api.decline_invitation("token-cy", &for_cy[0].id)
        .expect("decline");
    assert!(api.invitations("token-cy").expect("declined").is_empty());
    assert!(api.me("token-cy").expect("cy").1.is_empty());
    assert!(
        api.team_invitations("token-ada", &lab.id)
            .expect("answered")
            .is_empty()
    );

    let dee = vec!["dee@example.com".to_owned()];
    let sent = api
        .invite("token-ada", &lab.id, &dee, Some("org:admin"))
        .expect("invite dee");
    assert_eq!(sent[0].role, "org:admin");
    assert_eq!(
        status_of(api.revoke_invitation("token-bob", &lab.id, &sent[0].id)),
        403
    );
    api.revoke_invitation("token-ada", &lab.id, &sent[0].id)
        .expect("revoke");
    assert!(api.invitations("token-dee").expect("revoked").is_empty());
}

#[test]
fn the_fake_server_lists_removes_and_lets_members_leave() {
    let server = FakeServer::start();
    let api = Api {
        server: server.url(),
    };
    let lab = |role: &str| FakeTeam {
        id: "org_lab".to_owned(),
        name: "Lab".to_owned(),
        role: role.to_owned(),
    };
    server.add_team("ada", lab("org:admin"));
    server.add_team("bob", lab("org:member"));
    server.add_team("cy", lab("org:member"));
    let members = api.team_members("token-bob", "org_lab").expect("members");
    let listed: Vec<(&str, Option<&str>, &str)> = members
        .iter()
        .map(|member| {
            (
                member.user_id.as_str(),
                member.email.as_deref(),
                member.role.as_str(),
            )
        })
        .collect();
    assert_eq!(
        listed,
        vec![
            ("ada", Some("ada@example.com"), "org:admin"),
            ("bob", Some("bob@example.com"), "org:member"),
            ("cy", Some("cy@example.com"), "org:member"),
        ]
    );
    assert_eq!(status_of(api.team_members("token-eve", "org_lab")), 403);
    assert_eq!(
        status_of(api.remove_member("token-bob", "org_lab", "cy")),
        403
    );
    assert_eq!(
        status_of(api.remove_member("token-ada", "org_lab", "ada")),
        400
    );
    assert_eq!(
        status_of(api.remove_member("token-ada", "org_lab", "eve")),
        404
    );
    api.remove_member("token-ada", "org_lab", "cy")
        .expect("remove");
    assert!(api.me("token-cy").expect("cy").1.is_empty());

    let space = api
        .create_space("token-bob", "org_lab", "Notes")
        .expect("space");
    api.leave_team("token-ada", "org_lab").expect("ada leaves");
    assert!(api.me("token-ada").expect("ada").1.is_empty());
    assert_eq!(
        api.me("token-bob").expect("bob").1,
        vec![Team {
            id: "org_lab".to_owned(),
            name: "Lab".to_owned(),
            role: "org:admin".to_owned(),
        }]
    );
    assert_eq!(status_of(api.leave_team("token-ada", "org_lab")), 403);
    assert_eq!(server.space_ids(), vec![space.id]);
    api.leave_team("token-bob", "org_lab").expect("bob leaves");
    assert!(server.space_ids().is_empty());
}
