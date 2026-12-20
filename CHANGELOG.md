# Changelog

All notable changes to this project are documented here.  The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

### Added

- Tiling (`T`), adding a session (`+`) and toggling the workspace
  sidebar (`TAB`) in `agent-shell-deck-command-map`, for use from a
  shell.
- With agent-shell's `agent-shell-prefer-viewport-interaction`, sessions
  are shown through their viewports wherever the deck shows a session
  (visit, peek, tile, add, a new workspace, starting an agent), which
  are created if missing.  Renaming a session renames its viewport.
- Marks in the dashboard and sidebar (`m`, `u`, `U`); on a project
  heading, `m` and `u` act on the whole project.
- Folding projects (`TAB`, `S-TAB`) and moving between them (`M-n`,
  `M-p`).
- Project workspaces (`w`, `agent-shell-deck-workspace-project`): a tab
  per project with a sidebar listing its sessions; the project's
  sessions shown from any tab switch to it.
- Sending a prompt to sessions from the dashboard or sidebar (`s`,
  `agent-shell-deck-send`), queued for agents in a turn.  Idle sessions
  with unsent input at their prompt, and starting ones, are skipped,
  so that input is never merged into the prompt.
- `agent-shell-deck-workspace-project` (`p` in
  `agent-shell-deck-command-map`) opens the project chosen with
  `C-x p p` when run from `project-switch-commands`, else the one at
  point in a list, else the current buffer's; `C-u` reads one.  The
  README shows how to bind it in `project-prefix-map`.  Switching to the
  workspace of a project without sessions asks for an agent and starts
  it in the new tab.
- `q` in `agent-shell-deck-command-map` closes the workspace tab
  (`agent-shell-deck-workspace-close`).
- Notifications by kind (`permission`, `input`, `unread`, `failed`,
  `exited`, `reminder`), each routed to its own list of notifiers in
  `agent-shell-deck-notifiers`.  They name the tool call awaiting
  permission, the question asked, why a turn stopped, or the error.
- Reminders for a permission request or question still unanswered after
  agent-shell's `agent-shell-idle-timeout`.
- The workspace, opened without sessions as after restarting Emacs,
  offers to restore the sessions open at the last exit, through
  agent-shell's `agent-shell-restore-all-sessions`, into its main area.
- Desktop notifications (`agent-shell-deck-notify-desktop`, freedesktop
  D-Bus), on by default, when Emacs has D-Bus support, for every kind
  but `unread` while Emacs has no focus.  One per session; clicking
  shows the session; withdrawn once the session no longer needs you.
  Without a notification service, they are off after one warning.

### Changed

- Outside a session list, `agent-shell-deck-workspace-add` reads a
  session the main area does not show, instead of selecting the current
  shell, which is already shown.
- Requires agent-shell 1.0.10.  Its session-titled buffer names
  (`Claude @ proj: Fix tests`) show as the agent name in the Session
  column, the title staying in its own column.  Renaming leaves the
  viewport to agent-shell, which now renames it along.
- Starting an agent (`c`, `C`, `agent-shell-deck-new`,
  `agent-shell-deck-resume`) offers the known projects through
  `project-prompter`, defaulting to the project at point, instead of
  reading a directory name.
- A workspace without sessions leaves the main area as it was, instead
  of showing the empty dashboard beside the empty sidebar.
- Sessions are grouped by the project project.el finds, instead of by
  Git repository first.  A backend in `project-find-functions` that
  claims a directory containing repositories now groups them together,
  and submodules are grouped under their parent project (per
  `project-vc-merge-submodules`).  Linked worktrees stay grouped under
  their repository.
- `agent-shell-deck-notifiers` replaces `agent-shell-deck-notify-function`.
  Notifiers are called with the shell buffer, the notification kind and
  a detail, instead of a buffer and a text.  A setting of the old
  option is ignored; to turn notifications off, set the new one to nil.
- Unusual stop reasons are shown as text in the lists
  (`token limit reached`, `request limit reached`, `refused`).

- Workspace tabs are recognized by a tab parameter instead of their
  name, so they can be renamed.  A workspace tab created by 0.1.0 is
  not recognized; close it and open the workspace again.

- Restart, interrupt, kill, acknowledge, peek (`SPC`) and tile (`T`)
  act on the marked sessions, else on the project of a heading line,
  else on the session at point, with one confirmation for several.
  `agent-shell-deck-reload`, `-interrupt`, `-kill` and `-acknowledge`
  take a list of buffers.
- The dashboard groups sessions strictly by project; the "Needs
  attention" group is gone.  Headings show session and attention
  counts, and sessions needing you come first within their project.
- Dashboard columns fit the window: the title follows the session name
  and takes the remaining width, the Project column is gone (the heading
  names the project), and Agent, Model, Since and Branch are dropped in
  that order in narrow windows.  Below 32 columns of title, the
  dashboard uses the compact layout.
- The compact layout (workspace sidebar) shows a one-character state
  glyph, the session and its title, and headings keep their counts in
  view.
- agent-shell's default buffer names are shortened to the agent name and
  `<N>` suffix, when the project they name is the group heading's.
- The linked-worktree marker `⑂` precedes the branch name, so it
  survives truncation.

### Fixed

- A buffer replacing the dashboard or sidebar in a window is no longer
  overwritten with the session list.  On Emacs 31, a new agent shown
  where the dashboard was lost its prompt and never finished starting
  ("No live prompt to render above").
- Starting an agent uses `agent-shell-preferred-agent-config` without
  asking when it names an agent, as agent-shell does; only
  `(preselect . AGENT)` still asks.
- An agent dying in a turn keeps the failure that preceded its exit,
  which names the exit status, as its reason, in the list and in the
  `exited` notification, instead of "agent process exited".
- `M-x customize-group RET agent-shell-deck` shows the dashboard,
  workspace and worktree options before those files are loaded.
- Installing with `package-vc-install` no longer byte-compiles the
  tests, which failed to load.
- Restarting a session (`R`) keeps its directory; agent-shell's restart
  started it again in the project root, or wherever
  `agent-shell-cwd-function` said.
- An error in a `project-find-functions` backend is reported once per
  directory, which is grouped with no project, instead of stopping
  every update.
- Changing `agent-shell-deck-mode-line` with `customize` or `setopt`
  shows or hides the indicator at once, and no count is computed for a
  custom mode line while `agent-shell-deck-mode` is off.
- After `tab-bar-undo-close-tab` brings back a workspace tab, the
  workspace command restores its sidebar instead of leaving the tab.
  `agent-shell-deck-workspace-toggle-sidebar` refuses outside a
  workspace.
- Repeated `j` goes on through the sessions needing you instead of
  returning to the first after each one it acknowledged.
- Killing or restarting the session at point in a list leaves point on
  the same line instead of the first.
- The dashboard and the sidebar keep their position while shown in
  another tab, or after switching away and back, instead of returning
  to the top after any agent event.
- Removing a worktree no longer deletes agent-shell transcripts that Git
  ignores (agent-shell adds `.agent-shell/` to `.git/info/exclude`), or
  untracked files hidden by `status.showUntrackedFiles`.  A locked
  worktree, or one with submodules, is refused before its sessions are
  killed, and the checks are repeated after the confirmation.
- A failure reason or session title spanning several lines no longer
  splits its row or completion candidate; its first non-blank line is
  shown.
- An error in a notifier is reported as a warning instead of leaving
  the dashboard and mode line stale until the next event.
- Input steered into a session waiting on a question no longer shows it
  as waiting on permission.
- The mode-line indicator showed as `*invalid*` when
  `global-mode-string` was empty, as in a default Emacs, and could
  change the meaning of a single construct already there.
- Repositories using Git's reftable backend showed the branch
  `.invalid`; their branch is now left blank.
- Adding a session the workspace already shows (`+`) selects its window
  instead of re-tiling the main area.
- Removing a worktree reached through a symbolic link no longer fails
  with "Not a worktree".
- Git commands for worktrees no longer act on another repository when
  Emacs inherited `GIT_INDEX_FILE` or other repository variables, as it
  does when started by Git.
- Creating a worktree no longer fails when a locked worktree on the
  starting commit is missing (on unmounted media).
- A worktree created from a session on a detached HEAD starts from that
  commit, instead of from the main worktree's HEAD.
- The uncommitted changes reported when creating a worktree are those
  of the worktrees on the commit it starts from, instead of always the
  main worktree's.

## [0.1.0] - 2026-11-17

### Added

- Session dashboard (`agent-shell-deck`): state, project, branch, agent,
  model, time in state and title for every agent-shell session, with a
  "Needs attention" group followed by one group per project.
- Event-driven state tracking (`agent-shell-deck-mode`) distinguishing
  working, permission, question, failed, exited, unreviewed and ready
  sessions, with explicit acknowledgement rules.
- Commands to visit, start, resume, restart, rename, interrupt, kill and
  acknowledge sessions, and to visit the next session needing attention.
- Mode-line attention count and echo-area notifications.
- Optional tab-bar workspace with a session sidebar and tiling.
- Optional Git worktree commands: create a worktree and start an agent in
  it, remove a worktree without forcing, open Magit or VC on a session.
