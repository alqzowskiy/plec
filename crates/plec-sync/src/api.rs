use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::Path;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use reqwest::blocking::{Body, Client, RequestBuilder, Response};
use reqwest::header::{AUTHORIZATION, CONTENT_TYPE};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::json;
use sha2::{Digest, Sha256};

use crate::SyncError;
use crate::client::encode_component;
use crate::doc::AttachmentEntry;
use crate::store::hex;

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
const TRANSFER_TIMEOUT: Duration = Duration::from_secs(30 * 60);
const JSON: &str = "application/json";
const READ_CHUNK: usize = 64 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct User {
    pub id: String,
    pub name: String,
    pub email: String,
    pub image_url: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct Team {
    pub id: String,
    pub name: String,
    pub role: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct Tokens {
    pub access_token: String,
    pub refresh_token: String,
    pub user: User,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct SharedSpace {
    pub id: String,
    pub name: String,
    pub team: Team,
    pub member_count: u64,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
pub struct Member {
    pub user_id: String,
    pub name: String,
    pub image_url: Option<String>,
    pub role: String,
}

#[derive(Deserialize)]
struct MeResponse {
    user: User,
    teams: Vec<Team>,
}

#[derive(Deserialize)]
struct UploadResponse {
    #[serde(default)]
    exists: bool,
    upload_url: Option<String>,
}

#[derive(Deserialize)]
struct DownloadResponse {
    url: String,
}

#[derive(Deserialize)]
struct ErrorResponse {
    error: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Api {
    pub server: String,
}

fn http_client() -> Result<&'static Client, SyncError> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    CLIENT
        .get_or_init(|| {
            Client::builder()
                .user_agent(concat!("plec/", env!("CARGO_PKG_VERSION")))
                .connect_timeout(CONNECT_TIMEOUT)
                .timeout(None)
                .build()
                .map_err(|error| error.to_string())
        })
        .as_ref()
        .map_err(|error| SyncError::Network(error.clone()))
}

fn network(error: impl std::fmt::Display) -> SyncError {
    SyncError::Network(error.to_string())
}

fn checked(response: Response) -> Result<Vec<u8>, SyncError> {
    let status = response.status().as_u16();
    let body = response.bytes().map_err(network)?.to_vec();
    if status == 401 {
        return Err(SyncError::Unauthorized);
    }
    if !(200..300).contains(&status) {
        let message = serde_json::from_slice::<ErrorResponse>(&body)
            .map(|error| error.error)
            .unwrap_or_else(|_| String::from_utf8_lossy(&body).trim().to_owned());
        return Err(SyncError::Http { status, message });
    }
    Ok(body)
}

fn parsed<T: DeserializeOwned>(response: Response) -> Result<T, SyncError> {
    let body = checked(response)?;
    serde_json::from_slice(&body).map_err(|error| SyncError::Parse(error.to_string()))
}

fn content_type_for(path: &Path) -> &'static str {
    let extension = path
        .extension()
        .and_then(|extension| extension.to_str())
        .map(str::to_lowercase)
        .unwrap_or_default();
    match extension.as_str() {
        "pdf" => "application/pdf",
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        "svg" => "image/svg+xml",
        "txt" => "text/plain",
        "md" => "text/markdown",
        "csv" => "text/csv",
        "json" => "application/json",
        "html" | "htm" => "text/html",
        "epub" => "application/epub+zip",
        "zip" => "application/zip",
        "mp3" => "audio/mpeg",
        "mp4" => "video/mp4",
        _ => "application/octet-stream",
    }
}

fn hash_file(path: &Path) -> Result<AttachmentEntry, SyncError> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; READ_CHUNK];
    let mut size = 0u64;
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        size += read as u64;
        hasher.update(&buffer[..read]);
    }
    Ok(AttachmentEntry {
        sha256: hex(&hasher.finalize()),
        size,
    })
}

fn temporary_name(destination: &Path) -> String {
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let name = destination
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default();
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_nanos());
    format!(
        ".{name}.{}.{nanos}.{}.download",
        std::process::id(),
        COUNTER.fetch_add(1, Ordering::SeqCst)
    )
}

impl Api {
    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.server.trim().trim_end_matches('/'))
    }

    fn authorized(builder: RequestBuilder, access_token: &str) -> RequestBuilder {
        builder.header(AUTHORIZATION, format!("Bearer {access_token}"))
    }

    fn json_body(builder: RequestBuilder, body: &serde_json::Value) -> RequestBuilder {
        builder
            .header(CONTENT_TYPE, JSON)
            .body(body.to_string())
            .timeout(REQUEST_TIMEOUT)
    }

    fn get_json<T: DeserializeOwned>(
        &self,
        path: &str,
        access_token: &str,
    ) -> Result<T, SyncError> {
        let request = Self::authorized(http_client()?.get(self.url(path)), access_token)
            .timeout(REQUEST_TIMEOUT);
        parsed(request.send().map_err(network)?)
    }

    fn post_json<T: DeserializeOwned>(
        &self,
        path: &str,
        access_token: Option<&str>,
        body: &serde_json::Value,
    ) -> Result<T, SyncError> {
        let mut request = http_client()?.post(self.url(path));
        if let Some(access_token) = access_token {
            request = Self::authorized(request, access_token);
        }
        parsed(Self::json_body(request, body).send().map_err(network)?)
    }

    pub fn sign_in_url(&self, state: &str) -> String {
        format!(
            "{}?state={}",
            self.url("/app/signin"),
            encode_component(state)
        )
    }

    pub fn team_page_url(&self) -> String {
        self.url("/team")
    }

    pub fn exchange(&self, code: &str) -> Result<Tokens, SyncError> {
        self.post_json("/api/auth/exchange", None, &json!({ "code": code }))
    }

    pub fn refresh(&self, refresh_token: &str) -> Result<Tokens, SyncError> {
        self.post_json(
            "/api/auth/refresh",
            None,
            &json!({ "refresh_token": refresh_token }),
        )
    }

    pub fn sign_out(&self, access_token: &str) -> Result<(), SyncError> {
        let request = Self::json_body(
            Self::authorized(
                http_client()?.post(self.url("/api/auth/signout")),
                access_token,
            ),
            &json!({}),
        );
        checked(request.send().map_err(network)?).map(|_| ())
    }

    pub fn me(&self, access_token: &str) -> Result<(User, Vec<Team>), SyncError> {
        let me: MeResponse = self.get_json("/api/me", access_token)?;
        Ok((me.user, me.teams))
    }

    pub fn spaces(&self, access_token: &str) -> Result<Vec<SharedSpace>, SyncError> {
        self.get_json("/api/spaces", access_token)
    }

    pub fn create_space(
        &self,
        access_token: &str,
        org_id: &str,
        name: &str,
    ) -> Result<SharedSpace, SyncError> {
        self.post_json(
            "/api/spaces",
            Some(access_token),
            &json!({ "org_id": org_id, "name": name }),
        )
    }

    pub fn delete_space(&self, access_token: &str, space_id: &str) -> Result<(), SyncError> {
        let request = Self::authorized(
            http_client()?.delete(self.url(&format!("/api/spaces/{}", encode_component(space_id)))),
            access_token,
        )
        .timeout(REQUEST_TIMEOUT);
        checked(request.send().map_err(network)?).map(|_| ())
    }

    pub fn members(&self, access_token: &str, space_id: &str) -> Result<Vec<Member>, SyncError> {
        self.get_json(
            &format!("/api/spaces/{}/members", encode_component(space_id)),
            access_token,
        )
    }

    pub fn upload_attachment(
        &self,
        access_token: &str,
        space_id: &str,
        path: &Path,
    ) -> Result<AttachmentEntry, SyncError> {
        let entry = hash_file(path)?;
        let content_type = content_type_for(path);
        let response: UploadResponse = self.post_json(
            &format!("/api/spaces/{}/attachments", encode_component(space_id)),
            Some(access_token),
            &json!({
                "sha256": entry.sha256,
                "size": entry.size,
                "content_type": content_type,
            }),
        )?;
        if response.exists {
            return Ok(entry);
        }
        let upload_url = response.upload_url.ok_or_else(|| {
            SyncError::Parse("the server sent neither exists nor upload_url".to_owned())
        })?;
        let body = Body::sized(File::open(path)?, entry.size);
        let request = http_client()?
            .put(upload_url)
            .header(CONTENT_TYPE, content_type)
            .body(body)
            .timeout(TRANSFER_TIMEOUT);
        checked(request.send().map_err(network)?)?;
        Ok(entry)
    }

    pub fn download_attachment(
        &self,
        access_token: &str,
        space_id: &str,
        sha256: &str,
        destination: &Path,
    ) -> Result<(), SyncError> {
        let response: DownloadResponse = self.get_json(
            &format!(
                "/api/spaces/{}/attachments/{}",
                encode_component(space_id),
                encode_component(sha256)
            ),
            access_token,
        )?;
        let folder = destination
            .parent()
            .ok_or_else(|| SyncError::Io("the destination has no folder".to_owned()))?;
        fs::create_dir_all(folder)?;
        let temporary = folder.join(temporary_name(destination));
        let result = (|| {
            let mut response = http_client()?
                .get(&response.url)
                .timeout(TRANSFER_TIMEOUT)
                .send()
                .map_err(network)?;
            let status = response.status().as_u16();
            if !(200..300).contains(&status) {
                return Err(SyncError::Http {
                    status,
                    message: "the attachment could not be downloaded".to_owned(),
                });
            }
            let mut file = File::create(&temporary)?;
            let mut hasher = Sha256::new();
            let mut buffer = vec![0u8; READ_CHUNK];
            loop {
                let read = match response.read(&mut buffer) {
                    Ok(read) => read,
                    Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
                    Err(error) => return Err(error.into()),
                };
                if read == 0 {
                    break;
                }
                hasher.update(&buffer[..read]);
                file.write_all(&buffer[..read])?;
            }
            file.sync_all()?;
            let actual = hex(&hasher.finalize());
            if actual != sha256 {
                return Err(SyncError::Document(format!(
                    "the downloaded attachment has hash {actual}, expected {sha256}"
                )));
            }
            fs::rename(&temporary, destination)?;
            Ok(())
        })();
        if result.is_err() {
            let _ = fs::remove_file(&temporary);
        }
        result
    }
}
