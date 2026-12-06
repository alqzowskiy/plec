use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::error::{PluraError, PluraResult};

pub const MACOS_PACKAGE: &str = "Plura-macos-universal.zip";
pub const CHECKSUMS_FILE: &str = "checksums.txt";
const REPOSITORY_URL: &str = env!("CARGO_PKG_REPOSITORY");
const REQUEST_TIMEOUT: Duration = Duration::from_secs(60);
const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(900);
const COPY_BUFFER_BYTES: usize = 64 * 1024;

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ReleaseInfo {
    pub version: String,
    pub notes: String,
    pub page_url: String,
    pub published: String,
    pub package_url: Option<String>,
    pub package_checksum: Option<String>,
}

pub trait ReleaseSource: Send + Sync {
    fn latest_release_json(&self) -> PluraResult<String>;
    fn text(&self, url: &str) -> PluraResult<String>;
    fn download(&self, url: &str, destination: &Path) -> PluraResult<()>;
}

#[derive(Deserialize)]
struct PublishedRelease {
    tag_name: String,
    #[serde(default)]
    body: Option<String>,
    #[serde(default)]
    html_url: String,
    #[serde(default)]
    published_at: Option<String>,
    #[serde(default)]
    assets: Vec<PublishedAsset>,
}

#[derive(Deserialize)]
struct PublishedAsset {
    name: String,
    browser_download_url: String,
}

pub fn latest_release_endpoint() -> String {
    let path = REPOSITORY_URL
        .trim_end_matches('/')
        .trim_end_matches(".git")
        .rsplit('/')
        .take(2)
        .collect::<Vec<_>>();
    match path.as_slice() {
        [repository, owner] => {
            format!("https://api.github.com/repos/{owner}/{repository}/releases/latest")
        }
        _ => REPOSITORY_URL.to_owned(),
    }
}

pub fn parse_version(text: &str) -> Option<(u64, u64, u64)> {
    let core = text
        .trim()
        .trim_start_matches('v')
        .split(['-', '+'])
        .next()?;
    let mut parts = core.split('.').map(|part| part.parse::<u64>().ok());
    let version = (parts.next()??, parts.next()??, parts.next()??);
    parts.next().is_none().then_some(version)
}

pub fn is_newer(candidate: &str, current: &str) -> bool {
    match (parse_version(candidate), parse_version(current)) {
        (Some(candidate), Some(current)) => candidate > current,
        _ => false,
    }
}

pub fn checksum_for(checksums: &str, file_name: &str) -> Option<String> {
    checksums.lines().find_map(|line| {
        let (digest, name) = line.split_once(char::is_whitespace)?;
        let name = name.trim().trim_start_matches('*');
        let is_sha256 = digest.len() == 64
            && digest
                .chars()
                .all(|character| character.is_ascii_hexdigit());
        (name == file_name && is_sha256).then(|| digest.to_lowercase())
    })
}

pub fn latest_release(source: &dyn ReleaseSource) -> PluraResult<ReleaseInfo> {
    let published: PublishedRelease = serde_json::from_str(&source.latest_release_json()?)
        .map_err(|error| {
            PluraError::Parse(format!("the release information is not readable: {error}"))
        })?;
    let version = published.tag_name.trim().trim_start_matches('v').to_owned();
    if parse_version(&version).is_none() {
        return Err(PluraError::Parse(format!(
            "'{}' is not a version number",
            published.tag_name
        )));
    }
    let asset_url = |name: &str| {
        published
            .assets
            .iter()
            .find(|asset| asset.name == name)
            .map(|asset| asset.browser_download_url.clone())
    };
    let package_url = asset_url(MACOS_PACKAGE);
    let package_checksum = match asset_url(CHECKSUMS_FILE) {
        Some(url) if package_url.is_some() => source
            .text(&url)
            .ok()
            .and_then(|checksums| checksum_for(&checksums, MACOS_PACKAGE)),
        _ => None,
    };
    Ok(ReleaseInfo {
        version,
        notes: published.body.unwrap_or_default(),
        page_url: published.html_url,
        published: published.published_at.unwrap_or_default(),
        package_url,
        package_checksum,
    })
}

pub fn available_update(
    source: &dyn ReleaseSource,
    current_version: &str,
) -> PluraResult<Option<ReleaseInfo>> {
    let release = latest_release(source)?;
    Ok(is_newer(&release.version, current_version).then_some(release))
}

pub fn file_checksum(path: &Path) -> PluraResult<String> {
    let mut file = fs::File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; COPY_BUFFER_BYTES];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hasher
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

pub fn download_package(
    source: &dyn ReleaseSource,
    release: &ReleaseInfo,
    folder: &Path,
) -> PluraResult<PathBuf> {
    let url = release.package_url.as_deref().ok_or_else(|| {
        PluraError::not_found(format!("a macOS package in release {}", release.version))
    })?;
    let expected = release.package_checksum.as_deref().ok_or_else(|| {
        PluraError::not_found(format!(
            "a checksum for the macOS package in release {}",
            release.version
        ))
    })?;
    fs::create_dir_all(folder)?;
    let destination = folder.join(MACOS_PACKAGE);
    let _ = fs::remove_file(&destination);
    source.download(url, &destination)?;
    let actual = file_checksum(&destination)?;
    if actual != expected.to_lowercase() {
        let _ = fs::remove_file(&destination);
        return Err(PluraError::invalid(
            "the downloaded update does not match its published checksum and was discarded",
        ));
    }
    Ok(destination)
}

pub struct HttpReleaseSource {
    client: reqwest::blocking::Client,
}

impl HttpReleaseSource {
    pub fn new() -> PluraResult<Self> {
        let client = reqwest::blocking::Client::builder()
            .user_agent(concat!("plura/", env!("CARGO_PKG_VERSION")))
            .connect_timeout(REQUEST_TIMEOUT)
            .timeout(DOWNLOAD_TIMEOUT)
            .build()
            .map_err(network_error)?;
        Ok(Self { client })
    }

    fn fetch(&self, url: &str) -> PluraResult<reqwest::blocking::Response> {
        self.client
            .get(url)
            .header("Accept", "application/vnd.github+json")
            .send()
            .and_then(reqwest::blocking::Response::error_for_status)
            .map_err(network_error)
    }
}

fn network_error(error: reqwest::Error) -> PluraError {
    PluraError::Network(error.to_string())
}

impl ReleaseSource for HttpReleaseSource {
    fn latest_release_json(&self) -> PluraResult<String> {
        self.fetch(&latest_release_endpoint())?
            .text()
            .map_err(network_error)
    }

    fn text(&self, url: &str) -> PluraResult<String> {
        self.client
            .get(url)
            .send()
            .and_then(reqwest::blocking::Response::error_for_status)
            .and_then(reqwest::blocking::Response::text)
            .map_err(network_error)
    }

    fn download(&self, url: &str, destination: &Path) -> PluraResult<()> {
        let mut response = self
            .client
            .get(url)
            .send()
            .and_then(reqwest::blocking::Response::error_for_status)
            .map_err(network_error)?;
        let mut file = fs::File::create(destination)?;
        let mut buffer = vec![0u8; COPY_BUFFER_BYTES];
        loop {
            let read = response
                .read(&mut buffer)
                .map_err(|error| PluraError::Network(error.to_string()))?;
            if read == 0 {
                break;
            }
            file.write_all(&buffer[..read])?;
        }
        file.sync_all()?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PACKAGE_BYTES: &[u8] = b"pretend this is a zip archive";

    struct FakeSource {
        release_json: String,
        checksums: String,
    }

    impl FakeSource {
        fn publishing(version: &str, checksum: &str) -> Self {
            let release_json = serde_json::json!({
                "tag_name": format!("v{version}"),
                "body": "### Added\n\n- A new thing.\n",
                "html_url": format!("https://example.org/releases/v{version}"),
                "published_at": "2027-01-15T10:00:00Z",
                "assets": [
                    {"name": "plura-mcp-linux-x86_64.tar.gz", "browser_download_url": "https://example.org/linux"},
                    {"name": MACOS_PACKAGE, "browser_download_url": "https://example.org/package"},
                    {"name": CHECKSUMS_FILE, "browser_download_url": "https://example.org/checksums"}
                ]
            })
            .to_string();
            Self {
                release_json,
                checksums: format!(
                    "{}  plura-mcp-linux-x86_64.tar.gz\n{checksum}  {MACOS_PACKAGE}\n",
                    "0".repeat(64)
                ),
            }
        }
    }

    impl ReleaseSource for FakeSource {
        fn latest_release_json(&self) -> PluraResult<String> {
            Ok(self.release_json.clone())
        }

        fn text(&self, url: &str) -> PluraResult<String> {
            assert_eq!(url, "https://example.org/checksums");
            Ok(self.checksums.clone())
        }

        fn download(&self, url: &str, destination: &Path) -> PluraResult<()> {
            assert_eq!(url, "https://example.org/package");
            fs::write(destination, PACKAGE_BYTES)?;
            Ok(())
        }
    }

    fn package_checksum() -> String {
        crate::vault::revision_of(PACKAGE_BYTES)
    }

    #[test]
    fn versions_are_compared_numerically() {
        assert!(is_newer("0.10.0", "0.9.9"));
        assert!(is_newer("v1.0.0", "0.99.99"));
        assert!(is_newer("0.1.1", "0.1.0"));
        assert!(!is_newer("0.1.0", "0.1.0"));
        assert!(!is_newer("0.1.0", "0.2.0"));
        assert!(!is_newer("nonsense", "0.1.0"));
        assert!(!is_newer("1.2", "0.1.0"));
        assert_eq!(parse_version("v2.3.4-beta.1+build"), Some((2, 3, 4)));
        assert_eq!(parse_version("1.2.3.4"), None);
    }

    #[test]
    fn endpoint_follows_the_repository_of_this_build() {
        let endpoint = latest_release_endpoint();
        assert!(endpoint.starts_with("https://api.github.com/repos/"));
        assert!(endpoint.ends_with("/plura/releases/latest"));
    }

    #[test]
    fn newer_release_is_offered_with_package_and_checksum() {
        let source = FakeSource::publishing("0.2.0", &package_checksum());
        let update = available_update(&source, "0.1.0")
            .expect("check")
            .expect("update is available");
        assert_eq!(update.version, "0.2.0");
        assert_eq!(update.notes, "### Added\n\n- A new thing.\n");
        assert_eq!(update.page_url, "https://example.org/releases/v0.2.0");
        assert_eq!(
            update.package_url.as_deref(),
            Some("https://example.org/package")
        );
        assert_eq!(update.package_checksum, Some(package_checksum()));
    }

    #[test]
    fn same_or_older_release_is_not_offered() {
        let source = FakeSource::publishing("0.2.0", &package_checksum());
        assert_eq!(available_update(&source, "0.2.0").expect("check"), None);
        assert_eq!(available_update(&source, "1.0.0").expect("check"), None);
    }

    #[test]
    fn verified_package_is_downloaded() {
        let directory = tempfile::tempdir().expect("tempdir");
        let source = FakeSource::publishing("0.2.0", &package_checksum());
        let release = latest_release(&source).expect("release");
        let package = download_package(&source, &release, directory.path()).expect("download");
        assert_eq!(fs::read(&package).expect("read"), PACKAGE_BYTES);
        assert_eq!(
            file_checksum(&package).expect("checksum"),
            package_checksum()
        );
    }

    #[test]
    fn package_with_wrong_checksum_is_discarded() {
        let directory = tempfile::tempdir().expect("tempdir");
        let source = FakeSource::publishing("0.2.0", &"a".repeat(64));
        let release = latest_release(&source).expect("release");
        let error = download_package(&source, &release, directory.path()).expect_err("mismatch");
        assert_eq!(error.code(), "invalid_argument");
        assert!(!directory.path().join(MACOS_PACKAGE).exists());
    }

    #[test]
    fn release_without_package_or_checksum_cannot_be_installed() {
        let directory = tempfile::tempdir().expect("tempdir");
        let source = FakeSource {
            release_json: r#"{"tag_name":"v0.3.0","assets":[]}"#.to_owned(),
            checksums: String::new(),
        };
        let release = latest_release(&source).expect("release");
        assert_eq!(release.package_url, None);
        let error = download_package(&source, &release, directory.path()).expect_err("no package");
        assert_eq!(error.code(), "not_found");
    }

    #[test]
    fn unreadable_release_information_is_reported() {
        let source = FakeSource {
            release_json: "<html>rate limited</html>".to_owned(),
            checksums: String::new(),
        };
        assert!(matches!(latest_release(&source), Err(PluraError::Parse(_))));
        let odd_tag = FakeSource {
            release_json: r#"{"tag_name":"nightly"}"#.to_owned(),
            checksums: String::new(),
        };
        assert!(matches!(
            latest_release(&odd_tag),
            Err(PluraError::Parse(_))
        ));
    }

    #[test]
    fn checksums_file_is_matched_by_exact_name() {
        let digest = "A".repeat(64);
        let listing = format!("{digest} *{MACOS_PACKAGE}\nshort  other.zip\n");
        assert_eq!(checksum_for(&listing, MACOS_PACKAGE), Some("a".repeat(64)));
        assert_eq!(checksum_for(&listing, "other.zip"), None);
        assert_eq!(checksum_for(&listing, "missing.zip"), None);
    }
}
