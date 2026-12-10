# Team mode

Team mode lets several people work in one space at the same time. Everyone keeps the space as a folder of plain files on their own Mac, and Plec keeps those folders in sync through the Plec sync server at `sync.plec.dev`. A teammate's edit shows up on your screen within a second or two, and the home page shows who is online.

Team mode is optional. Working alone needs no account, and a space you have not shared never talks to the server.

Team mode is free while it is new.

[Русская версия](TEAM.ru.md)

## What you need

- Plec 0.4.0 or newer on every Mac.
- An account at `sync.plec.dev`. You sign up with your email address and a code sent to it. The website is only for signing in; everything else happens in the app.
- A team. Every shared space belongs to one team, and everyone in that team can open and edit it. A team has up to 20 people for now. You do not need one in advance: Plec creates it when you share your first space.

## Sign in

1. Open Settings and choose the Account tab.
2. Press Sign In. Your browser opens the sign-in page.
3. Sign in or create an account. When the browser asks to open Plec, allow it.

Plec keeps its sign-in in your Keychain. Sign Out on the same tab removes it from this Mac.

## Share a space

1. Open the space you want to share.
2. Click the space name at the top of the sidebar and choose Share Space.
3. Choose a team, or, if you have none yet, keep the suggested name for a new one. You can type the email addresses of the people you want to work with right there.
4. Press Share (or Create Team and Share).

Plec creates the team if needed, sends the invitations, then uploads the notes, boards and attachments and shows the progress. A large space with many PDFs takes a while. When it finishes, the space appears for everyone in the team.

## Teams and invitations

Settings, Account is where teams live:

- **Your teams.** Each team lists its members and, for admins, the invitations that have not been answered yet.
- **Create a team.** Type a name under New Team and press Create Team. You become its admin.
- **Invite people.** Admins press Invite People, enter one or more email addresses and choose Member or Admin. Each person gets an email. Admins can revoke an invitation that has not been answered, and can remove a member; that person loses access to the team's spaces, and their copies stay on their Mac.
- **Answer an invitation.** Invitations sent to your email address appear in the space menu, on the home page and in Settings, Account, with Accept and Decline. The link in the invitation email opens Plec at the same place. If you do not have Plec yet, install it from plec.dev and sign in with the address the invitation was sent to.
- **Leave a team.** Press Leave Team. You lose access to its spaces; your copies stay as plain folders. If you are the last admin, another member becomes admin. If you are the last member, leaving deletes the team and its shared spaces from the server, and your files stay on your Mac.

The Invite button next to the space name on the home page opens the same invitation form for the space's team.

## Open a team space

1. Click the space name at the top of the sidebar. Spaces of your teams are listed under Team Spaces.
2. Choose one, pick an empty folder and press Open.

Plec downloads the space into that folder and keeps it in sync from then on. Each person has their own copy, so the folder can live anywhere on your Mac.

## Working together

- **Who is here.** The home page shows your teammates next to the space name. People who have the space open right now are shown brighter.
- **Who is in which file.** When a teammate has a note, paper or board open, their initials appear next to it in the lists and in the sidebar, at the top of the open note or board, and as a colored ring on its node in the graph. "Is editing" with a pencil means they typed or moved something in the last few seconds; "is viewing" means it is open on their screen.
- **Sync status.** A colored dot next to the space name shows the state of sync. Click it for details. Synced means your copy matches what the team sees. Syncing means your latest changes are on their way. Offline means Plec cannot reach the server: keep working, your changes are saved on this Mac and are sent when the connection comes back.
- **Editing the same note.** When two people change the same note at the same time, both changes are kept and merged. Nobody's text is thrown away, and nothing asks you to pick a version.
- **Boards.** Cards, notes, sections and arrows are merged one by one. If two people move the same card at the same moment, the later move wins.
- **Agents.** An agent connected through MCP changes the files of the space like you do, so its changes reach the team too. Undoing an agent's work in Agent Activity is shared in the same way.
- **Other editors.** You can keep editing the folder in Obsidian or any text editor. Edits made while Plec has the space open are sent right away; edits made while Plec is closed are picked up and merged the next time Plec opens the space.

## Your files and the server

The files on your Mac stay the source of truth. They are the same Markdown and JSON Canvas files as in any other space and open without Plec.

A shared space has one extra folder, `.plec/sync`, with the merge history of every note and board and the changes waiting to be sent. Leave it alone; deleting it turns the folder back into an ordinary local space.

The server stores, for each shared space: the notes, boards and attachments, their change history, and the team the space belongs to. It does not store your other spaces, your settings or your agent connections. Content travels over encrypted connections and is kept on servers in Frankfurt, Germany. It is not end-to-end encrypted, so the server can read it. Accounts and teams (names, email addresses, profile pictures) are handled by [Clerk](https://clerk.com).

Attachments can be up to 200 MB each and up to 1 GB per space.

## Stop sharing

- **Pause sync on this Mac.** Sign Out in Settings. The folder stays as it is and catches up after you sign in again.
- **Leave a team.** Press Leave Team in Settings, Account. Its spaces stop syncing on your Macs, and your copies remain as plain folders.
- **Keep a copy as a local space.** Quit Plec and delete the `.plec/sync` folder inside the space. The next time you open it, it is an ordinary space that only you edit.
- **Delete a shared space from the server.** This is not in the app yet.

## Known limits

- Deleting an attachment is not shared yet: the file stays in the other copies.
- Two boards with the same name, created at the same time on two Macs, become one board.
- If Plec cannot apply a teammate's change to a note on your Mac, for example because the file on disk is broken, it leaves that note as it is and reports the problem in the sync status details.
