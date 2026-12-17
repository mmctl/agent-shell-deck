# agent-shell-deck

A dashboard and workspace for supervising several concurrent
[agent-shell](https://github.com/xenodium/agent-shell) sessions in Emacs.

agent-shell-deck is a frontend only.  Agents, ACP and model communication
stay in agent-shell; this package lists the shells, tracks which ones need
you, and gives them a place to live.

- **Dashboard**: every session with its state, title, branch, agent and
  model, grouped by project, with the sessions needing you first in each
  project.  Columns fit the window.
- **Attention tracking**: distinguishes permission requests, agent
  questions, failures, exited agents and unreviewed completions.  Jump to
  the next session needing you; optional mode-line count; notifications
  routed by kind, with reminders for unanswered requests.
- **Workspace** (optional): a tab-bar tab with a session sidebar and the
  agents in the main area, one at a time or tiled; also one tab per
  project, for running a fleet of agents per project.
- **Git worktrees** (optional): create a worktree on a new or existing
  branch and start an agent there; remove it when done.

Updates are event-driven, from agent-shell's own event API.  There is no
polling timer.

## Requirements

- Emacs 30.1 or newer
- agent-shell 0.96.1 or newer (and its dependencies acp and shell-maker)
- Optional: Magit, for `agent-shell-deck-worktree-status`
- Git 2.31 or newer, for the worktree commands

agent-shell is distributed through MELPA with date-based versions, which
`Package-Requires` cannot compare against 0.96.1.  agent-shell-deck checks
agent-shell's version string at load time and warns if it is older.
MELPA must be in `package-archives` for agent-shell to be installable.

## Installation

With `package-vc` (Emacs 30+):

```elisp
(package-vc-install "https://github.com/mmctl/agent-shell-deck")
```

With `use-package`:

```elisp
(use-package agent-shell-deck
  :vc (:url "https://github.com/mmctl/agent-shell-deck" :rev :newest)
  :bind-keymap ("C-c d" . agent-shell-deck-command-map)
  :init
  (with-eval-after-load 'agent-shell
    (agent-shell-deck-mode 1)))
```

Manually: put the `.el` files on your `load-path`, then
`(require 'agent-shell-deck-dashboard)`, plus `agent-shell-deck-workspace`
and `agent-shell-deck-worktree` if you want them.

## Minimal configuration

Nothing is bound by default.  The shortest useful setup:

```elisp
(keymap-global-set "C-c d" 'agent-shell-deck-command-map)
(agent-shell-deck-mode 1)
```

`agent-shell-deck-mode` tracks sessions from the moment it is enabled.
Opening the dashboard or the workspace enables it too, but sessions that
finished a turn before that are not marked.

## Entry points

| Key (in `agent-shell-deck-command-map`) | Command | Does |
|---|---|---|
| `d` | `agent-shell-deck` | Open the dashboard |
| `w` | `agent-shell-deck-workspace` | Switch to the workspace tab, or back |
| `j` | `agent-shell-deck-next` | Visit the next session needing attention (repeat to cycle) |
| `v` | `agent-shell-deck-visit` | Visit a session, read with completion |
| `n` | `agent-shell-deck-new` | Start an agent in a directory |
| `r` | `agent-shell-deck-resume` | Start an agent and pick an earlier session to resume |
| `t` | `agent-shell-deck-worktree-new` | Create a worktree and start an agent in it |
| `p` | `agent-shell-deck-workspace-project` | Switch to the current project's workspace tab, or back |

## Dashboard

`M-x agent-shell-deck` opens `*Agent Deck*`.

Commands marked "targets" below act on several sessions: the marked
sessions if any, else all sessions of the project when point is on its
heading, else the session on the current line.  The others act on the
session on the current line.

| Key | Command |
|---|---|
| `RET` | Visit the session |
| `o` / `C-o` | Show it in another window, selecting it (in its project's workspace tab, if it has one) / keeping point here (in this tab) |
| `c` / `C` | New session / resume an earlier session, in the project at point |
| `r` | Rename |
| `R` | Restart the agents and resume their conversations (targets; `C-u R`: fresh conversations).  Losing a conversation is confirmed once.  Of several sessions, working ones are skipped and the rest are shown outside the selected window |
| `i` | Interrupt the working agents (targets; cancels pending permission requests).  Several are confirmed together |
| `k` | Kill the sessions, after one confirmation (targets); agent-shell asks again for a session with queued prompts |
| `w` | Open the workspace of the project at point (see [Project workspaces](#project-workspaces)) |
| `s` | Send a prompt, read in the minibuffer (targets; several are confirmed) |
| `a` / `A` | Acknowledge (targets) / all sessions |
| `m` / `u` | Mark / unmark the session, or on a heading every session of the project |
| `U` | Unmark all |
| `TAB` | Fold or unfold the project at point (from its heading or any of its sessions) |
| `S-TAB` | Fold all projects, or unfold them if all are folded |
| `M-n` / `M-p` | Next / previous project heading |
| `j` | Visit the next session needing attention |
| `W` / `D` | Create a worktree with a new agent / remove the worktree at point |
| `v` | Magit (or `vc-dir`) for the session's checkout |
| `g` | Refresh |
| `S` | Sort by the column at point, within each project |

**Sending prompts.**  `s` sends the prompt without showing the shells.
An agent in the middle of a turn gets it the way your
`agent-shell-busy-submit-default-function` says: by default it is
queued and sent when the turn ends (or steered into the turn, if you
chose that); text typed at its prompt is left alone.  A session is
skipped if its agent has exited or has no session yet (still
starting), or if it is idle with text typed but not sent at its prompt,
because agent-shell would send that text along.  The echo area reports
what was sent, queued, steered and skipped, and why.  Earlier prompts
are in the minibuffer history.  A prompt sent this way is new input, so
it clears the `review` and `failed` marks of the sessions it reaches
(acknowledgement rule 3 below).

Marked sessions carry a `>` and stay marked across updates and folding;
the mode line shows how many are marked.  A restarted session is a new
buffer and comes back unmarked.  A folded project shows its
heading only, ending in `…`.  Marks and folds belong to each list: the
dashboard and the workspace sidebar have their own.

Sessions are grouped by project, projects sorted by name, and sorted by
urgency within a project.  Each heading shows the number of sessions
and how many need you.  The project is the one project.el finds, so
backends in `project-find-functions` and `project-vc-merge-submodules`
apply.  Sessions in linked worktrees are grouped under their
repository, so all agents on one repository appear together.
Sessions outside any project are grouped under "No project".  Two
projects with the same name are shown by their full directory.

Columns: State, Session, Title (or the reason for a failure), Branch
(`⑂` marks a linked worktree), Agent, Model, and Since (the time of the
session's last state-changing event: input, turn end, request, answer,
error or exit).  Session is the buffer name, except that agent-shell's
default names (`Claude Agent @ my-project<2>`) are shortened to the
agent and suffix (`Claude<2>`) when the heading names the same project.

Columns are as wide as their contents need and the title takes the rest
of the window.  When the window is too narrow for a title of 32
columns, Agent, Model, Since and Branch are left out, in that order;
below that, the dashboard switches to the compact layout of the
workspace sidebar: a state glyph, the session and the title.  The
layout fits the narrowest window showing the dashboard and follows
window resizing; width changes that resize no window, such as turning
on line numbers or scaling text, take effect at the next update or on
`g`.  Because widths are recomputed on every update, `{` and `}`
(`tabulated-list` column resizing) are disabled.

## Session states

| State | Glyph | Meaning | Needs you |
|---|---|---|---|
| `permission` | `!` | Waiting for a permission decision | yes |
| `question` | `?` | Waiting for an answer to an agent's form question (ACP elicitation) | yes |
| `failed` | `x` | The last request failed; the reason is shown | until acknowledged |
| `exited` | `-` | The agent process has exited (restart with `R`) | until acknowledged |
| `review` | `*` | A turn completed and you have not looked at it | until acknowledged |
| `working` | `~` | The agent is processing | no |
| `starting` | `.` | The agent is initializing | no |
| `ready` | (blank) | Idle | no |

Glyphs are used in the compact layout; hovering shows the state's name.
In compact headings, `(3, 1!)` means three sessions, one needing you.

**Acknowledgement.**  A `review`, `failed` or `exited` mark is cleared
when:

1. the shell (or its viewport) becomes the buffer of the selected window,
   unless `agent-shell-deck-acknowledge-on-visit` is nil;
2. you acknowledge it with `a` or `A`; or
3. you submit new input to the agent.

With `agent-shell-deck-acknowledge-on-visit` enabled (the default), a turn
that completes while you are looking at the shell (selected window,
focused frame) is not marked.  An interrupted turn is not marked.
`permission` and `question` cannot be acknowledged: they end when answered
or interrupted.

## Notifications

When a session starts needing you, the deck notifies you, unless you are
looking at it (its shell or viewport in the selected window of a focused
frame).  Each notification has a kind, and goes to the functions
`agent-shell-deck-notifiers` lists for that kind:

| Kind | Sent when | Detail |
|---|---|---|
| `permission` | the agent asks for permission to run a tool | the tool call's title and kind |
| `input` | the agent asks a question | the question's first line |
| `unread` | a turn completed, unless interrupted | why it stopped, unless it simply finished |
| `failed` | a request failed | the error's first line |
| `exited` | the agent process exited | none |
| `reminder` | a permission request or question is still unanswered | what is awaited |

A reminder is sent once per request, after agent-shell's
`agent-shell-idle-timeout` seconds (30 by default; it can be set per
event, with the keys `permission-request` and `elicitation-request`).

By default every kind is shown in the echo area
(`agent-shell-deck-notify-echo`), and every kind but `unread` also as a
desktop notification (`agent-shell-deck-notify-desktop`) when Emacs is
built with D-Bus support.

Desktop notifications use the freedesktop notification service, as most
Linux desktops provide it:

- They appear only while no Emacs frame has focus; set
  `agent-shell-deck-notify-desktop-unfocused-only` to nil to see them
  always.
- A session has at most one: a new one replaces the previous.
- Clicking one shows the session, switching to its project workspace
  tab, and raises the frame.
- It is withdrawn once the session no longer needs you: acknowledged,
  answered, or killed, or when `agent-shell-deck-mode` is turned off.

A notifier is called with the shell
buffer, the kind, and the detail (a string or nil);
`agent-shell-deck-notification-text` formats the kind and detail as one
line.  To leave out completed turns and add a notifier of your own, for
example one using the alert package:

```elisp
(defun my-agent-alert (buffer kind detail)
  (alert (agent-shell-deck-notification-text kind detail)
         :title (buffer-name buffer)))

(setopt agent-shell-deck-notifiers
        '((permission agent-shell-deck-notify-echo my-agent-alert)
          (input agent-shell-deck-notify-echo my-agent-alert)
          (failed agent-shell-deck-notify-echo)
          (exited agent-shell-deck-notify-echo)
          (reminder my-agent-alert)))
```

Setting `agent-shell-deck-notifiers` to nil turns all notifications
off.  An error in a notifier is reported as a warning naming it.

## Workspace

`M-x agent-shell-deck-workspace` creates (or switches to) a tab named
"Agents" with a compact session list in a side window and the most urgent
session in the main area.  Run it again to return to the previous tab.

While the workspace tab is current, sessions opened through
agent-shell-deck (the sidebar, the dashboard, `agent-shell-deck-next`, new
sessions and worktrees) appear in the main area.  Nothing else changes:
files, compilation buffers and Magit display according to your usual
rules.  Other tabs are only affected by project workspaces, below.  The sidebar is a side window
with the `no-delete-other-windows` parameter, so `delete-other-windows`
(and Magit's full-frame display, which uses it) leaves it in place; only
the `delete-other-windows` case is covered by tests.

Sidebar keys, in addition to the dashboard's:

| Key | Command |
|---|---|
| `SPC` | Show the targets in the main area, tiled if several, keeping the sidebar selected |
| `T` | Tile the targets in a grid and select the first (`C-u N T`: the N most urgent) |
| `+` | Add the session at point to the tiled sessions |

Also available: `agent-shell-deck-workspace-close`,
`agent-shell-deck-workspace-toggle-sidebar`.

The workspace is optional.  Dashboard users who never open it get no tab,
no sidebar and no display changes.

### Project workspaces

`agent-shell-deck-workspace-project` (`w` in a list, `p` in the
command map) creates (or switches to) a workspace for one project: a
tab named "Agents: <project>" whose sidebar lists that project's
sessions only, and in which new sessions default to the project.  Run
it again to return to the previous tab.  The project is the one chosen
with `C-x p p` (see below), else the one at point in the dashboard or
sidebar, else the current buffer's; outside any project, or with
`C-u`, it is read from the projects that have sessions.  A linked Git
worktree belongs to its repository's workspace.

Switching to the workspace of a project without sessions asks for an
agent and starts it in the new tab, in the project root (for a linked
worktree, the worktree).  `C-g` at that question leaves no tab behind.

Once a project has a workspace in the frame, showing one of its sessions
through agent-shell-deck switches to that tab, from any tab: `RET` and
`o` in a list, visiting with completion, `j`.  This takes precedence
over your `display-buffer-alist`.  Peeking (`C-o`, `SPC`) keeps the
list selected, so it shows the session in the current tab.  Sessions
being started or restarted are shown where they would be anyway (the
current workspace's main area, or your `agent-shell-display-action`),
since agent-shell may show them later or several at once.  The workspace listing every session keeps
listing the project, marked `[tab]`.  Several project workspaces and the
workspace of all sessions can be open at once; closing one kills only
its sidebar.

With agent-shell's `agent-shell-prefer-viewport-interaction` set,
agent-shell-deck shows a session's viewport wherever it would show the
shell: visiting, peeking, tiling, adding, a new workspace and starting
an agent.  A viewport is created if the session has none.  The project
tab is still chosen from the shell's directory, and renaming a session
(`r`) renames its viewport along.

Workspace tabs are recognized by a tab parameter, not by name, so
renaming them is fine.

### project.el

Nothing is bound in project.el's maps.  To open a project's workspace
with `C-x p a`, and from the `C-x p p` menu:

```elisp
(with-eval-after-load 'project
  (keymap-set project-prefix-map "a" #'agent-shell-deck-workspace-project)
  (add-to-list 'project-switch-commands
               '(agent-shell-deck-workspace-project "Agents") t))
```

The menu entry takes its key from `project-prefix-map`.  If
`project-switch-commands` is set to `project-prefix-or-any-command`,
the first line is all you need (`add-to-list` fails on that value).

`C-x p k` (`project-kill-buffers`) kills the project's agent shells
and its workspace sidebar too: `agent-shell-mode` derives from
`comint-mode` and the sidebar from `special-mode`, both matched by
`project-kill-buffer-conditions` by default.

## Git worktrees

`agent-shell-deck-worktree-new` asks for a branch (new, existing local, or
remote-tracking), a base for a new branch (default: the branch checked out
where you are), and a directory (default: a sibling of the repository,
`<repo>-worktrees/<branch>`), then creates the worktree and starts an
agent in it.  Uncommitted changes in your checkout are not carried over;
their number is reported.

`agent-shell-deck-worktree-remove` removes a linked worktree.  A worktree
with modified or untracked files is refused before anything happens; this
includes files agents leave, such as agent-shell transcripts under
`.agent-shell/`, so commit, move or delete those first.  Otherwise it asks
for confirmation, naming the sessions running in the worktree, kills them
and runs `git worktree remove` without `--force`.  Files ignored by Git
are deleted with the worktree.  Branches are never deleted.

Worktrees separate source trees.  They are **not** a security boundary: an
agent in a worktree can read and write anything its process can.

## Customization

`M-x customize-group RET agent-shell-deck`.

| Option | Default | Purpose |
|---|---|---|
| `agent-shell-deck-acknowledge-on-visit` | `t` | Selecting a session's window acknowledges it |
| `agent-shell-deck-notifiers` | echo area; desktop for all but `unread` | Notifiers for each kind of notification (see Notifications) |
| `agent-shell-deck-notify-desktop-unfocused-only` | `t` | Desktop notifications only while Emacs has no focus |
| `agent-shell-deck-mode-line` | `t` | Show `Deck:N` in `global-mode-string` |
| `agent-shell-deck-dashboard-buffer-name` | `"*Agent Deck*"` | Dashboard buffer name |
| `agent-shell-deck-workspace-tab-name` | `"Agents"` | Workspace tab name |
| `agent-shell-deck-workspace-sidebar-side` | `left` | Sidebar side |
| `agent-shell-deck-workspace-sidebar-width` | `32` | Sidebar width |
| `agent-shell-deck-worktree-location-function` | sibling directory | Default worktree directory; `agent-shell-deck-worktree-inside-location` matches agent-shell's `.agent-shell/worktrees` |

Faces: `agent-shell-deck-permission`, `-input`, `-failed`, `-exited`,
`-unread`, `-working`, `-starting`, `-ready`, `-heading`, `-dimmed`,
`-mode-line`.  All inherit from standard faces (`error`, `warning`,
`success`, `shadow`, `bold`, `default`), so they follow light, dark and
high-contrast themes.

To place the indicator yourself (for example in a custom mode line), set
`agent-shell-deck-mode-line` to nil and use the mode-line construct
`agent-shell-deck-mode-line-format`.

## Limitations

- The `question` state requires agent-shell's elicitation support, which
  agent-shell 0.96.1 keeps behind an internal experimental flag.  Agents
  asking in prose produce `review`, like any completed turn.
- An agent that answers a cancellation with an error, rather than the
  `cancelled` stop reason, is shown as `failed`.
- Sessions are the live agent-shell buffers.  Closed sessions are not
  listed; resume them with `C` / `agent-shell-deck-resume` where the agent
  supports listing sessions.
- The model and title columns, process-exit detection, viewport
  acknowledgement and showing viewports use agent-shell internals
  (documented in `docs/architecture.md`).  If upstream changes them,
  those features degrade to empty columns, or sessions shown through
  their shells, rather than errors.  The check for unsent
  input before sending a prompt also uses an internal; if it stops
  working, `s` sends nothing to idle sessions and says why (busy ones,
  whose prompt is not touched, still get it queued).  The tool call and
  question in notifications are read from event data agent-shell does
  not document; if it changes, notifications come without them.
- Remote (TRAMP) directories: listed, but not inspected for Git state,
  and not supported by the worktree commands.  Bare repositories,
  submodules and `--separate-git-dir` checkouts are not supported by the
  worktree commands.
- Moving a workspace tab to another frame (`tab-bar-move-tab-to-frame`,
  `tab-bar-detach-tab`) loses its sidebar; run the workspace command
  again to bring it back.  The `[tab]` marker reflects the frame that
  was selected when the list was last updated.
- Tab parameters, which mark workspace tabs, are known to survive tab
  switches, renames and `tab-bar-undo-close-tab` on Emacs 31.1; Emacs
  30.1 was not tested.
- Multiple frames and GUI focus handling are not covered by the automated
  tests, nor are desktop notifications against a real notification
  server.  On Wayland, clicking a notification may show the session
  without raising the Emacs frame: Emacs does not pass on the activation
  token the compositor requires.
- In a text terminal that does not report focus, Emacs counts as
  unfocused, so desktop notifications appear while you use it.

## Compatibility

Tested with GNU Emacs 31.1 and agent-shell 0.96.1 (acp 0.18.2,
shell-maker 0.98.2, both from upstream checkouts and from MELPA packages
20261113, 20261021 and 20261029), git 2.56.  Emacs 30.1 is the declared minimum but
was not available for testing.

## Development

```sh
make deps     # clone agent-shell, acp.el, shell-maker, package-lint into .dev/
make compile  # byte-compile with warnings as errors
make lint     # checkdoc and package-lint
make test     # ERT: unit, workspace, worktree and integration tests
make all      # all of the above
```

`DEPS_DIR=/path make test` uses dependency checkouts elsewhere.  Unit
tests replace the agent-shell boundary with a fake.  Integration tests run
the real agent-shell against `test/mock-acp-agent.py`, a small ACP agent,
and are skipped without `python3`.  Worktree tests run real git in
temporary repositories.

Design notes, the upstream API inventory and the private dependencies are
in `docs/architecture.md`.

## License

GPL-3.0-or-later.  See `LICENSE`.
