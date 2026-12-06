# Security policy

## Supported versions

Security fixes are made for the latest released version.

## Reporting a vulnerability

Please do not open a public issue for a security problem.

Use the "Report a vulnerability" button on the Security tab of the repository, which opens a private advisory visible only to the maintainers. Include what you found, how to reproduce it and what an attacker could do with it.

You can expect a first answer within a week. Once a fix is released, the advisory is published and you are credited unless you prefer otherwise.

## What Plura does and does not do

Knowing the design helps judge what counts as a vulnerability.

- Plura is local-first. There is no account, no cloud service and no telemetry.
- The only network access is to arxiv.org: metadata when you import a paper, and the PDF when you ask for it.
- Your data is plain files in a folder you choose. Plura does not encrypt them. Protect the folder the way you protect any other documents.
- The MCP server gives the connected client read and write access to the vault, and to nothing outside it. It cannot delete files permanently. Connect only clients you trust.
- Connecting to Claude Desktop edits one configuration file, after showing you the exact change and making a backup.

Reports of particular interest: a way to read or write files outside the vault through the app or the MCP server, a crafted vault file that executes code or corrupts other data, and any network request other than the ones listed above.
