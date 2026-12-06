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
- The network is used for three things only. arxiv.org is contacted when you import a paper from arXiv, and again for the PDF when you ask for it. doi.org is contacted when you import a paper by DOI. GitHub is asked once a day whether a newer release exists, and the update is downloaded from there when you choose to install it. The update check sends nothing about you or your vault and can be turned off in Settings.
- An update is installed only if its checksum matches the one published with the release, its bundle identifier and version are the expected ones, and its code signature verifies.
- Your data is plain files in a folder you choose. Plura does not encrypt them. Protect the folder the way you protect any other documents.
- The MCP server gives the connected client read and write access to the vault, and to nothing outside it. It cannot delete files permanently. Connect only clients you trust.
- Connecting an agent edits that agent's settings file and nothing else, after showing you the exact change and making a backup. A settings file Plura can not parse is left untouched.

Reports of particular interest: a way to read or write files outside the vault through the app or the MCP server, a crafted vault file that executes code or corrupts other data, any network request other than the ones listed above, and a way to make the app install something that is not a genuine release.
