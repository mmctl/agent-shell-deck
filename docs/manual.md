# agent-shell-deck manual

Installation and a quick start are in the [README](../README.md); design
notes in [architecture.md](architecture.md).

## Setup

Without a package manager, put the `.el` files on your `load-path` and
require all five, or generate their autoloads with `loaddefs-generate`:
the dashboard's and the command map's keys reach into every file.

MELPA versions agent-shell by date, which `Package-Requires` cannot
check, so agent-shell-deck warns at load time if agent-shell is older
than 1.0.10.

`agent-shell-deck-mode` tracks sessions from the moment it is enabled.
The dashboard and the workspace enable it too, but turns that finished
before then are not marked.  Its mode-line indicator, `Deck:N`, counts
the sessions needing you; `mouse-1` on it visits the next one, `mouse-3`
opens the dashboard.  `M-x agent-shell-deck-refresh` (`g` in a list)
recomputes everything, including the cached project of each directory.

## Commands

| Key (in `agent-shell-deck-command-map`) | Command | Does |
|---|---|---|
| `d` | `agent-shell-deck` | Open the dashboard |
| `w` | `agent-shell-deck-workspace` | Switch to the workspace tab, or back |
| `j` | `agent-shell-deck-next` | Visit the next session needing you (repeat to cycle) |
| `v` | `agent-shell-deck-visit` | Visit a session, read with completion |
| `n` | `agent-shell-deck-new` | Start an agent in a project or directory |
| `r` | `agent-shell-deck-resume` | Start an agent, resuming an earlier session |
| `t` | `agent-shell-deck-worktree-new` | Create a worktree and start an agent in it |
| `p` | `agent-shell-deck-workspace-project` | Switch to the current project's workspace tab, or back |
| `q` | `agent-shell-deck-workspace-close` | Close the current workspace tab, else this frame's "Agents" tab |
| `T` | `agent-shell-deck-workspace-tile` | Tile sessions read with completion in the main area (`C-u N`: the N most urgent) |
| `+` | `agent-shell-deck-workspace-add` | Add a session not shown yet to the tiled ones |
| `TAB` | `agent-shell-deck-workspace-toggle-sidebar` | Show or hide the workspace sidebar |

Commands that start an agent ask where, offering the known projects
through `project-prompter` (`C-x p p`'s question), with the project at
point or of the current buffer as the default; its `... (choose a dir)`
reads any directory.  They then ask which agent, unless agent-shell's
`agent-shell-preferred-agent-config` names one, as in
`(setopt agent-shell-preferred-agent-config 'claude-code)`.  Set to
`'(preselect . claude-code)`, it is only the default of the question.

## Dashboard

`M-x agent-shell-deck` opens `*Agent Deck*`.  `C-h m` lists its keys.

Keys marked *targets* act on the marked sessions, else on every session
of the project when point is on its heading, else on the session at
point.

| Key | Command |
|---|---|
| `RET` | Visit the session |
| `o` / `C-o` | Show it in another window and select it (in its project's workspace tab, if any) / keep point here (in this tab) |
| `c` / `C` | New session / resume an earlier one, by default in the project at point |
| `r` | Rename |
| `R` | Restart and resume the conversations (*targets*; `C-u R`: start fresh); losing a conversation is confirmed.  Of several, working sessions are skipped |
| `i` | Interrupt (*targets*); pending permission requests are cancelled |
| `k` | Kill after confirming (*targets*); agent-shell asks again for sessions with queued prompts |
| `s` | Send a prompt (*targets*) |
| `a` / `A` | Acknowledge (*targets*) / all sessions |
| `m` / `u` / `U` | Mark / unmark (on a heading: the whole project) / unmark all |
| `TAB` / `S-TAB` | Fold or unfold the project at point / all projects |
| `M-n` / `M-p` | Next / previous project |
| `j` | Visit the next session needing you |
| `w` | Open the project's workspace (see [Project workspaces](#project-workspaces)) |
| `W` / `D` | New worktree with an agent / remove the worktree at point, else one read |
| `v` | Magit (or `vc-dir`) on the session's checkout |
| `g` / `S` | Refresh / sort by the column at point |

`i` and `s` confirm several sessions once.

**Sending.**  `s` sends without showing the shells.  A session in a
turn gets the prompt as `agent-shell-busy-submit-default-function` says
(queued by default, or steered into the turn).  Skipped: exited
sessions, those without an agent session (starting, or failed to
start), and idle ones with unsent text at their prompt,
which agent-shell would send along.  The echo area reports what
happened to each.  Sending counts as new input, so it clears `review`
and `failed`.

**Marks and folds** belong to each list; the dashboard and the sidebar
have their own.  Marked sessions show `>`, folded projects end in `…`.
A restarted session comes back unmarked.

**Grouping.**  Sessions are grouped by the project project.el finds, so
`project-find-functions` backends and `project-vc-merge-submodules`
apply.  Linked worktrees are grouped under their repository.  Projects
are sorted by name, sessions by urgency; headings count sessions and
those needing you.

**Columns**: State, Session, Title (or the failure), Branch (`⑂`: a
linked worktree), Agent, Model and Since (the last state change).
agent-shell's names, like `Claude @ my-project: Fix flaky tests` or
`Claude Agent @ my-project<2>`, show as `Claude` and `Claude<2>` when
the heading names that project; under another heading (a linked
worktree, say) only the title is dropped, as the Title column has it.
The title takes the remaining width.  In narrow windows Agent, Model, Since and Branch
are dropped in that order, then the compact layout of the sidebar is
used.  Changes that resize no window, such as text scaling, apply at
the next update or `g`.

## Session states

| State | Glyph | Meaning | Needs you |
|---|---|---|---|
| `permission` | `!` | Waiting for a permission decision | yes |
| `question` | `?` | Waiting for an answer to a form question (ACP elicitation) | yes |
| `failed` | `x` | The last request failed; the reason is shown | until acknowledged |
| `exited` | `-` | The agent process exited (restart with `R`) | until acknowledged |
| `review` | `*` | A turn completed that you have not seen | until acknowledged |
| `working` | `~` | The agent is processing | no |
| `starting` | `.` | The agent is initializing | no |
| `ready` | (blank) | Idle | no |

Glyphs appear in the compact layout.  `(3, 1!)` in a compact heading
means three sessions, one needing you.

**Acknowledgement.**  `review`, `failed` and `exited` clear when the
shell or its viewport is shown in the selected window (unless
`agent-shell-deck-acknowledge-on-visit` is nil), on `a` or `A`, or on
new input to the agent.  A turn completing while you watch the shell,
or one you interrupted, is not marked.  `permission` and `question` end
only when answered or interrupted.

## Notifications

A session that starts needing you sends a notification, unless you are
watching it (shell or viewport in the selected window of a focused
frame).  `agent-shell-deck-notifiers` maps each kind to the functions
that receive it:

| Kind | Sent when | Detail |
|---|---|---|
| `permission` | the agent asks to run a tool | the tool call |
| `input` | the agent asks a question | the question |
| `unread` | a turn completed, unless interrupted | why it stopped, if unusual |
| `failed` | a request failed | the error |
| `exited` | the agent process exited | the failure just before, if any |
| `reminder` | a request is unanswered after `agent-shell-idle-timeout` (once) | what is awaited |

By default every kind goes to the echo area, and, when Emacs has D-Bus
support, every kind but `unread` also to a desktop notification
(freedesktop).  Desktop notifications appear only while Emacs has no
focus (`agent-shell-deck-notify-desktop-unfocused-only`), one per
session.  Clicking one shows the session; it is withdrawn once the
session no longer needs you.  If no notification service answers (no
session bus, as over SSH), you are warned once and desktop
notifications stay off until `agent-shell-deck-mode` is turned off and
on.

A notifier takes the shell buffer, the kind and the detail (a string or
nil).  For example, with the alert package and no completed turns:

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

nil turns notifications off.  A failing notifier is reported as a
warning.

## Workspace

`agent-shell-deck-workspace` opens a tab named "Agents": the sessions in
a side window, the most urgent one in the main area.  Run it again to go
back.

Opened without any session, as after restarting Emacs, it offers to
restore the sessions open when Emacs last exited (agent-shell's
`agent-shell-restore-all-sessions`), into the main area.  agent-shell
forgets them once answered.  Otherwise the main area keeps the buffer
shown before.

While it is the current tab, sessions shown through agent-shell-deck
(lists, `j`, new sessions and worktrees) use the main area; other
buffers display as usual.  Rules for agent-shell buffers in your
`display-buffer-alist` still come first.  `delete-other-windows`, and Magit's
full-frame display, leave the sidebar in place.  Without a workspace,
nothing about display changes.

Sidebar keys, besides the dashboard's:

| Key | Command |
|---|---|
| `SPC` | Show the *targets* in the main area, tiled if several, keeping the sidebar selected |
| `T` | Tile the *targets* (`C-u N T`: the N most urgent sessions) |
| `+` | Add the session at point to the tiled ones |

`T`, `+` and toggling the sidebar are also in the command map, for use
from a shell; there, `T` and `+` read the sessions.  Workspace tabs may be
renamed.  A workspace tab brought back with `tab-bar-undo-close-tab`
has no sidebar; the workspace command restores it.

### Project workspaces

`agent-shell-deck-workspace-project` (`w` in a list, `p` in the command
map) opens a tab "Agents: <project>" listing that project's sessions,
where new sessions default to the project.  The project is the one
chosen with `C-x p p`, else the one at point in a list, else the current
buffer's; with `C-u` or outside a project, it is read.  For a project
without sessions, it asks for an agent and starts one there (`C-g`
leaves no tab).

A project's sessions then open in its tab from any tab (`RET`, `o`,
visiting, `j`), regardless of `display-buffer-alist`; `RET`, visiting
and `j` select a session already shown in the current tab instead.
`C-o` and `SPC` show them in the current tab.  Starting and restarting never switch
tabs.  The "Agents" tab marks such projects `[tab]`.

### Viewports

With agent-shell's `agent-shell-prefer-viewport-interaction`, sessions
are shown through their viewports everywhere above, created if
missing.  Renaming a session (`r`) renames its viewport.

### project.el

To open a project's workspace with `C-x p a` and from the `C-x p p`
menu:

```elisp
(with-eval-after-load 'project
  (keymap-set project-prefix-map "a" #'agent-shell-deck-workspace-project)
  (add-to-list 'project-switch-commands
               '(agent-shell-deck-workspace-project "Agents") t))
```

If `project-switch-commands` is `project-prefix-or-any-command`, the
first line suffices.  `C-x p k` also kills the project's sidebar and the
agent shells inside its root (not those in sibling worktrees).

## Git worktrees

`agent-shell-deck-worktree-new` reads a branch (new, local or
remote-tracking), a base for a new branch (default: the one checked
out where you are) and a directory (default:
`<repo>-worktrees/<branch>`, with characters other than letters,
digits, `.`, `_` and `-` in the branch made `-`), creates the worktree
and starts an agent in it.  Uncommitted changes are not carried over; the command reports
those left in worktrees on the starting commit.

`agent-shell-deck-worktree-remove` refuses, before touching anything, a
worktree with modified or untracked files, agent-shell files in
`.agent-shell/` (even where Git ignores them), a lock or submodules.
Otherwise it confirms, naming the sessions it will kill, checks again,
and runs `git worktree remove` without `--force`.  Other ignored files,
such as build output, go with the worktree; the branch stays.

Worktrees separate source trees; they are **not** a security boundary.

## Customization

`M-x customize-group RET agent-shell-deck`.

| Option | Default | Purpose |
|---|---|---|
| `agent-shell-deck-acknowledge-on-visit` | `t` | Showing a session acknowledges it |
| `agent-shell-deck-notifiers` | echo; desktop but `unread` | Notifiers per kind |
| `agent-shell-deck-notify-desktop-unfocused-only` | `t` | Desktop notifications only without focus |
| `agent-shell-deck-mode-line` | `t` | `Deck:N` in `global-mode-string` |
| `agent-shell-deck-dashboard-buffer-name` | `"*Agent Deck*"` | Dashboard buffer |
| `agent-shell-deck-workspace-tab-name` | `"Agents"` | Workspace tab |
| `agent-shell-deck-workspace-sidebar-side` | `left` | Sidebar side |
| `agent-shell-deck-workspace-sidebar-width` | `32` | Sidebar width |
| `agent-shell-deck-worktree-location-function` | sibling directory | Worktree directory; `agent-shell-deck-worktree-inside-location` uses agent-shell's `.agent-shell/worktrees` |

Faces: `agent-shell-deck-permission`, `-input`, `-failed`, `-exited`,
`-unread`, `-working`, `-starting`, `-ready`, `-heading`, `-dimmed` and
`-mode-line`, inheriting from standard faces.  For a custom mode line,
set `agent-shell-deck-mode-line` to nil and use
`agent-shell-deck-mode-line-format`.

## Limitations

- Questions asked in prose, not as an elicitation form, show as
  `review`.
- An agent answering a cancellation with an error shows as `failed`.
- Only live sessions are listed; resume closed ones with `C`.
- The model and title columns, exit detection, viewports, the
  unsent-text check before sending and notification details rely on
  agent-shell internals ([architecture.md](architecture.md)).  If they
  change, columns go blank, sessions show through their shells, and `s`
  skips idle sessions, saying why.
- Remote (TRAMP) directories show no Git state.  Worktree commands do
  not support remote directories, bare repositories (except one named
  `.git` with linked worktrees beside it), submodules or
  `--separate-git-dir`.
- A workspace tab moved to another frame loses its sidebar; run the
  workspace command again.  Deleting a frame with workspace tabs leaves
  their sidebar buffers behind (not redrawn); kill them, or close the
  tabs first.
- On Wayland, clicking a notification may not raise the frame.
- In a terminal that does not report focus, desktop notifications appear
  while you use Emacs.
