mod instructions;
mod params;
mod render;
mod server;

use std::path::PathBuf;
use std::process::ExitCode;

use plura_core::settings::resolve_vault_path;
use plura_core::{Language, Workspace};
use rmcp::ServiceExt;

use server::PluraServer;

const USAGE: &str = "\
plura-mcp, the MCP server for a Plura knowledge base

Usage: plura-mcp [--vault <folder>]

Options:
  --vault <folder>  Space folder to serve. Defaults to the space that is open
                    in the Plura app.
  --version         Print the version and exit.
  --help            Print this help and exit.

The server speaks the Model Context Protocol over standard input and output.";

#[derive(Debug, PartialEq, Eq)]
enum Invocation {
    Serve { vault: Option<PathBuf> },
    Version,
    Help,
}

fn parse_arguments(arguments: impl IntoIterator<Item = String>) -> Result<Invocation, String> {
    let mut vault: Option<PathBuf> = None;
    let mut arguments = arguments.into_iter();
    while let Some(argument) = arguments.next() {
        match argument.as_str() {
            "--help" | "-h" => return Ok(Invocation::Help),
            "--version" | "-V" => return Ok(Invocation::Version),
            "--vault" => {
                let folder = arguments
                    .next()
                    .filter(|folder| !folder.is_empty())
                    .ok_or_else(|| "--vault needs a folder path".to_owned())?;
                vault = Some(PathBuf::from(folder));
            }
            other => match other.strip_prefix("--vault=") {
                Some(folder) if !folder.is_empty() => vault = Some(PathBuf::from(folder)),
                _ => return Err(format!("unknown argument '{other}'")),
            },
        }
    }
    Ok(Invocation::Serve { vault })
}

async fn serve(vault: Option<PathBuf>) -> Result<(), String> {
    let folder = resolve_vault_path(vault).ok_or_else(|| {
        "no space is open yet: create one in the Plura app or pass --vault <folder>".to_owned()
    })?;
    let shown_folder = folder.display().to_string();
    let workspace =
        tokio::task::spawn_blocking(move || Workspace::open(folder, Language::system()))
            .await
            .map_err(|failure| format!("cannot open the vault: {failure}"))?
            .map_err(|error| format!("cannot open the vault at {shown_folder}: {error}"))?;
    if let Err(error) = workspace.start_watching() {
        eprintln!("plura-mcp: file watching is off, {error}");
    }
    eprintln!("plura-mcp: serving {shown_folder}");
    let running = PluraServer::new(workspace)
        .serve(rmcp::transport::stdio())
        .await
        .map_err(|error| format!("cannot start the MCP session: {error}"))?;
    running
        .waiting()
        .await
        .map_err(|error| format!("the MCP session ended abnormally: {error}"))?;
    Ok(())
}

#[tokio::main]
async fn main() -> ExitCode {
    match parse_arguments(std::env::args().skip(1)) {
        Ok(Invocation::Help) => {
            println!("{USAGE}");
            ExitCode::SUCCESS
        }
        Ok(Invocation::Version) => {
            println!("plura-mcp {}", plura_core::version());
            ExitCode::SUCCESS
        }
        Ok(Invocation::Serve { vault }) => match serve(vault).await {
            Ok(()) => ExitCode::SUCCESS,
            Err(message) => {
                eprintln!("plura-mcp: {message}");
                ExitCode::FAILURE
            }
        },
        Err(message) => {
            eprintln!("plura-mcp: {message}\n\n{USAGE}");
            ExitCode::from(2)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(arguments: &[&str]) -> Result<Invocation, String> {
        parse_arguments(arguments.iter().map(|argument| (*argument).to_owned()))
    }

    #[test]
    fn vault_can_be_passed_in_both_forms() {
        let expected = Ok(Invocation::Serve {
            vault: Some(PathBuf::from("/tmp/My Vault")),
        });
        assert_eq!(parse(&["--vault", "/tmp/My Vault"]), expected);
        assert_eq!(parse(&["--vault=/tmp/My Vault"]), expected);
        assert_eq!(parse(&[]), Ok(Invocation::Serve { vault: None }));
    }

    #[test]
    fn help_and_version_are_recognized() {
        assert_eq!(parse(&["--help"]), Ok(Invocation::Help));
        assert_eq!(
            parse(&["--vault", "x", "--version"]),
            Ok(Invocation::Version)
        );
    }

    #[test]
    fn broken_arguments_are_reported() {
        assert!(parse(&["--vault"]).is_err());
        assert!(parse(&["--vault="]).is_err());
        assert!(parse(&["--wat"]).is_err());
    }
}
