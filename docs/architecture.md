# agent-shell-deck: architecture

This document records the integration assessment made before
implementation and the resulting design.  Keep the compatibility tables
current when upstream changes.

## 1. Upstream integration surface

Inspected: `agent-shell` 0.77.4 (MELPA 20260919), 0.96.1 (upstream
HEAD, 2026-11-13) and 1.0.10 (upstream HEAD, 2026-12-19), `acp.el`
0.15.2, 0.18.2 and 0.21.1, `shell-maker` 0.97.3, 0.98.2 and 0.98.5.
The package targets 1.0.10 only (decision 3 in `plan.md`).

### Public, documented API used

| API | Purpose | Notes |
|-----|---------|-------|
| `agent-shell-buffers` | enumerate live shells | stable since early versions |
| `agent-shell-status :shell-buffer` | `busy` / `blocked` / `ready` | `blocked` covers permission and elicitation |
| `agent-shell-initialized-p :shell-buffer` | `starting` vs. established | documented as "stable public API" |
| `agent-shell-session-id :shell-buffer` | session to resume on reload | documented as "stable public API" |
| `agent-shell-session-title :shell-buffer` | title column | documented as "stable public API" since 1.0 |
| `agent-shell-subscribe-to` / `agent-shell-unsubscribe` | event stream | the documented extension mechanism |
| `agent-shell-mode-hook` | attach to new shells | upstream docstring: "call `agent-shell-subscribe-to' from here" |
| `agent-shell-get-config` | agent identifier / display name | |
| `agent-shell-get-model-name` | model name | takes the private state alist as argument (see below) |
| `agent-shell-interrupt` | interrupt | honors `agent-shell-confirm-interrupt` |
| `agent-shell-restart :session-id` | restart / reload a session | public, autoloaded |
| `agent-shell-start :config` | start a shell programmatically | |
| `agent-shell-select-config` | agent picker | |
| `agent-shell-cwd-function` | choose the new shell's directory | defcustom, bound dynamically |
| `agent-shell-session-strategy` | `prompt` lists resumable sessions | defcustom, bound dynamically |
| `rename-buffer` | rename | since 1.0, agent-shell carries the viewport along and keeps the name across restarts and title changes |
| `agent-shell-restore-all-sessions` | restore the sessions open at the last exit, from an empty workspace | asks first; signals a `user-error` when there are none |
| `agent-shell-insert :text :submit :no-focus :shell-buffer` | send a prompt to an idle shell without showing it | submits whatever is typed at the prompt along with the text (see private access below) |
| `agent-shell-busy-submit-default-function` | send a prompt to a shell in a turn | defcustom since 0.77.3; queue (default) or steer; never touches the prompt |
| `agent-shell-steering-supported-p` | report whether a busy prompt was steered or queued | |
| `shell-maker-busy` | whether the shell is in a turn | |
| `agent-shell-idle-timeout` (function) | delay before a reminder | resolves the per-event value of the variable of the same name |

Events consumed: `init-finished`, `prompt-ready`, `session-selected`,
`input-submitted`, `turn-complete` (`:stop-reason`),
`permission-request` (`:request-id`, `:tool-call`),
`permission-response`, `elicitation-request` (`:request-id`,
`:message`) / `elicitation-response`, `error` (`:message`),
`session-title-changed` (`:title`), `config-option-update`,
`clean-up`.  All but the elicitation events are documented in
`agent-shell-subscribe-to`.  `agent-message-chunk` and
`tool-call-update` are ignored: they fire per streamed chunk and do not
change supervision state.  `idle` is not used (see section 3a).

### Private access (all in `agent-shell-deck-compat.el`)

| Access | Why unavoidable | Failure mode |
|--------|-----------------|--------------|
| `agent-shell--state` (buffer-local) | required argument of the public `agent-shell-get-model-name` | model column shows nothing |
| `(:client :process)` in that state | no event reports the agent process exiting while idle | an exited agent is shown as ready |
| `agent-shell-viewport--shell-buffer` | the public `agent-shell-shell-buffer` falls back to some shell of the current project (calling `agent-shell-cwd-function`) when a viewport has no shell; this runs from window-change hooks | visiting a viewport does not acknowledge its shell |
| `agent-shell--version` | MELPA's date-based versions satisfy any `Package-Requires` minimum, and no 1.0-only public API exists to probe | the load-time version warning is shown (or not) wrongly; nothing else depends on it |
| `agent-shell-viewport--buffer` | no public way to find or create the viewport of a given shell; `agent-shell-shell-buffer` goes the other way | with `agent-shell-prefer-viewport-interaction`, sessions are shown through their shells |
| `agent-shell--start`, `agent-shell--display-viewport-when-ready` | `agent-shell-start` always shows the shell; agent-shell's own viewport start (`agent-shell--dwim`) also inserts the current buffer's region or file | a new agent is shown through its shell |
| `agent-shell--auto-preferred-config` | `agent-shell-select-config` always shows the picker, with `agent-shell-preferred-agent-config` only as its default; agent-shell's own start commands consult this first, and resolving the preference by hand would copy its formats (`id`, `(auto . id)`, `(preselect . id)`, a full config) and the lookup in `agent-shell-agent-configs` | the picker is shown, preferred agent preselected |
| `agent-shell--prompt-input` | `agent-shell-insert` submits typed-but-unsent input together with the inserted text (shown by an integration test), and no public accessor tells whether there is any | **fails closed**: nothing is sent to an idle shell, and the report says why |

The process watcher wraps the agent process's own sentinel with
`add-function` on that process object.  No upstream function is advised
or redefined.

Each private access is wrapped in `ignore-errors` or `fboundp` and
covered by a test that runs against the real `agent-shell`, so
a structural change upstream degrades one column instead of breaking the
dashboard, and the test suite reports it.  The three viewport functions
are only checked with `fboundp`: removed, they fall back to the shell;
with a changed signature, displaying a session signals an error.  The unsent-input check is
the exception: it fails closed, because failing open would merge the
user's draft into a prompt.

### Undocumented event data (in `agent-shell-deck-compat.el`)

| Data | Used for | Failure mode |
|------|----------|--------------|
| `:title` and `:kind` of the `:tool-call` in `permission-request` (the key is documented, the tool call's structure is not) | notification detail | notified without detail; the permission integration test fails |
| `:message` of `elicitation-request` (the event is not documented) | notification detail | notified without detail; no test, the mock agent sends no elicitation |

### Sending prompts

`agent-shell-deck-compat-send` decides and submits without yielding,
so nothing can be typed between the check and the submission:

| Shell | Outcome |
|-------|---------|
| in a turn (`shell-maker-busy`, including permission and elicitation) | `agent-shell-busy-submit-default-function`; reported as queued, steered, or handed to a custom function; the prompt is untouched and restored by upstream when the queue drains |
| no session yet | skipped: `agent-shell-insert` would hold the text until `prompt-ready` and then submit it after anything typed meanwhile, and a second deferred insert fails silently |
| idle, unsent input at the prompt | skipped |
| idle, unsent input cannot be checked | skipped (fails closed) |
| idle, empty prompt | `agent-shell-insert :submit t :no-focus t` |

### Deliberately not used

- `agent-shell--display-buffer`, `agent-shell--permission-pending-p`,
  `agent-shell--append-transcript` (used by other extensions).
  `agent-shell-status` plus our own event-derived bookkeeping covers
  the same needs.  (`agent-shell--start` is used, only to start a shell
  showing its viewport; see above.)
- agent-shell 1.0's own front ends, each a subset of the deck's:
  `agent-shell-list-buffers` (a flat list of shells, without project
  groups, attention, notifications or commands acting on several),
  `agent-shell-new-worktree-shell` (a random branch from the current
  commit, with no removal) and `agent-shell-switch-buffer` (no routing
  to workspace tabs).  `agent-shell-rename-session` renames the
  session's title through the agent, only for agents supporting it;
  the deck's rename names the buffer, for any agent.
- `agent-shell-last-activity-time`: counts every notification, so it
  cannot say how long a session has waited.  The time a session entered
  its state is tracked from state-changing events instead.
- Advice on `switch-to-buffer` or global `display-buffer-alist` edits
  (agent-shell-workspace does both).  The workspace uses ordinary
  window parameters and `display-buffer` actions passed per call.

## 2. Assessment of existing extensions

| Package | Useful idea | Problem we avoid |
|---------|-------------|------------------|
| agent-shell-dashboard | "needs you" triage section | advises private `agent-shell--append-transcript`; shells out to `claude -p` for summaries |
| agent-shell-workspace | dedicated tab, sidebar, tiling | 2 s polling timer; global `switch-to-buffer` advice |
| agent-shell-manager | tabulated list of shells | 2 s polling; 23 reads of private state |
| agent-shell-hq | posframe/persp UI | extra dependencies (persp-mode, posframe) |
| agent-shell-sidebar | per-project side panel | calls private `agent-shell--start` |
| agent-shell-attention | event-driven pending tracking, jump to next | 1 s reconciliation timer; reads private state 29 times |

## 3. State model

Live status is derived on demand from upstream; only what upstream does
not keep is tracked here, in buffer-local variables of the shell buffer
(so it dies with the buffer).

Derived **status** (`agent-shell-deck-session-status`):

| Status | Source |
|--------|--------|
| `starting` | not `agent-shell-initialized-p` |
| `working` | `agent-shell-status` = `busy` |
| `permission` | `blocked`, unless every request known to be pending is an elicitation (also when the pending requests predate tracking) |
| `input` | `blocked`, and every known pending request is an elicitation (ACP form question) |
| `ready` | `agent-shell-status` = `ready` |
| `exited` | agent process no longer live |

Tracked **mark** (`agent-shell-deck-session-mark`): `nil`, `unread`
(a turn completed with a stop reason other than `cancelled`), or `failed`
(an `error` event, or the agent process exited).

Displayed **state** combines both: `permission`, `input`, `exited` and
`working` win; otherwise `unread` or `failed` if marked (so a failed
initialization shows as `failed`, not `starting`); otherwise `starting`
or `ready`.  A session *needs attention* when its state is
`permission`, `input`, `unread`, `failed`, or `exited` while still
marked (an exit always sets the `failed` mark).

**Acknowledgement**: a mark is cleared when (a) the shell or its
viewport becomes the buffer of the selected window (controlled by
`agent-shell-deck-acknowledge-on-visit`), (b) the user acknowledges it
explicitly, or (c) new input is submitted.  With acknowledge-on-visit
enabled, a completion that happens while the shell is in the selected
window of a focused frame is not marked; errors are always marked.  `permission` and `input` cannot be acknowledged; they end when
answered or interrupted.

Not observable, and therefore not represented: an agent whose turn ended
with a question in prose (it is `unread`, like any other completion).
An agent dying in a turn first fails its pending request (acp puts the
exit status in that error), then exits; the exit keeps that failure as
its reason.  An idle agent's exit has none.

Known limitations:
- `input` needs the agent to ask through an elicitation form, which
  agent-shell 1.0 renders for every agent.  Questions in prose are
  `unread`.
- An agent that answers a cancellation with an error instead of the
  `cancelled` stop reason is shown as `failed`.
- The "Since" column is the time a session entered its state.  It is an
  absolute time, so it never goes stale between redraws.

## 3a. Notifications

A notification is sent when a session starts needing attention, with a
kind and a one-line detail:

| Kind | Trigger | Detail |
|------|---------|--------|
| `permission` | `permission-request` | tool call title and kind |
| `input` | `elicitation-request` | first line of the question |
| `unread` | `unread` mark set | readable stop reason; nil for `end_turn` |
| `failed` | `failed` mark set by an `error` event | first line of the message |
| `exited` | process exit | nil |
| `reminder` | timer, see below | what is awaited |

- Nothing is sent for a watched session (selected window of a focused
  frame).  `unread` and `failed` follow the mark: no mark, no
  notification.  The `unread` detail is also the mark detail shown in
  the lists; the `failed` mark keeps the whole message.
- `agent-shell-deck-notifiers` maps each kind to a list of functions
  called with the buffer, the kind and the detail.  Each call is guarded:
  notifications run inside event handlers, timers and process sentinels,
  and an error must not skip the rest of the bookkeeping (time in state,
  scheduled update).  Errors are reported with `display-warning`.
- Reminders: each permission request or question starts a one-shot
  timer of `agent-shell-idle-timeout` seconds for its event.  When it
  fires, a reminder is sent if the pending entry recorded for that
  request is still in the list (compared by identity, so a later request
  reusing the id does not count).  The entry is gone once the request is
  answered, the turn ends or errs, the process exits, the buffer is
  killed or tracking stops, so timers are never cancelled.  Submitted
  input leaves it: steering into a blocked turn keeps the request open.
  Any `error` event clears all entries, since it cannot be tied to a
  request; an unrelated error while a request waits drops its reminder.
  Upstream's `idle` event is not used: any `tool-call-update` cancels
  it, including updates for other tool calls arriving while the request
  waits.
- Desktop (`agent-shell-deck-notify-desktop`): `notifications-notify`,
  loaded on first use; in the default routing only when Emacs has
  `dbusbind`.  Skipped while a frame's `frame-focus-state` is `t`
  (`unknown` counts as unfocused), unless
  `agent-shell-deck-notify-desktop-unfocused-only` is nil.  The shown id
  per buffer is kept in `agent-shell-deck--desktop-notifications` and
  passed as `:replaces-id`.  The coalesced update closes the
  notifications of sessions not needing attention (or no longer
  listed), so acknowledgement, answers, input and kills need no hooks of
  their own; turning the mode off closes all.  `:on-close` forgets an id
  the user dismissed.  The click action uses the selected frame, or
  another visible frame not on the daemon's initial terminal, and shows
  the session through the deck's display routing.  The body is escaped
  when the server announces `body-markup`.  Urgency is `normal`.

## 4. Modules

```
agent-shell-deck-compat.el   all agent-shell calls and private access
agent-shell-deck.el          session model, event tracking, attention,
                             shared commands, mode-line indicator
agent-shell-deck-dashboard.el  tabulated-list dashboard (also the sidebar):
                             project groups, window-fitted layout,
                             marks, folding
agent-shell-deck-workspace.el  tab-bar workspaces (all sessions or one
                             project), sidebar windows, tiling, routing
agent-shell-deck-worktree.el   git worktree creation/removal + launch
```

Dependency direction: compat <- core <- {dashboard, worktree} <-
workspace.  Only compat requires `agent-shell`.  Views register on
`agent-shell-deck-update-functions`, which core runs from one coalesced
zero-delay timer after relevant events, passing fresh session snapshots.

## 5. Workspace

- A workspace tab carries its scope in the tab parameter
  `agent-shell-deck-scope`: `all` for the workspace listing every
  session, or a project root.  tab-bar copies unknown tab parameters
  across switches, renames and `tab-bar-undo-close-tab` (verified on
  Emacs 31.1 only), so tabs can be renamed.  `tab-bar-duplicate-tab`
  does not copy it.
- One sidebar buffer per scope, `agent-shell-deck-workspace-sidebar-mode`
  (the dashboard mode, always compact).  A project's sidebar sets
  `agent-shell-deck-dashboard--root` to filter its sessions and
  `default-directory` to the root, so new sessions default to the
  project.  It is shown with `display-buffer-in-side-window` and
  `no-delete-other-windows`, so `delete-other-windows` and Magit's
  full-frame display keep it.  Only side windows count as the sidebar.
- Display goes through `agent-shell-deck-display-action-functions`,
  consulted only by deck commands, with the shell buffer when the
  command shows one known session (visit, next, peek) and nil when the
  buffer is not known yet (start, restart).
  - A known session whose project has a workspace tab other than the
    current one gets an action carrying that tab; the action function
    switches to it.  `RET`, `o`, completion and `j` pass the buffer and
    bind that action as `display-buffer-overriding-action`, so user
    `display-buffer-alist` rules cannot keep the session in this tab.
    Peeking (`C-o`, `SPC`) passes nil to stay in the current tab, which
    keeps the list selected.  Displays without a known buffer never
    switch tabs: agent-shell replays the binding of
    `display-buffer-overriding-action` for deferred displays, and bulk
    restarts display several shells in a row (each restart is wrapped
    in `save-selected-window`, because agent-shell selects the new
    shell).
  - Otherwise, while a workspace tab is current, the main area is used.
    The action is built on `display-buffer-use-some-window` (with a
    `some-window` function) and `display-buffer-in-direction`; it skips
    windows dedicated to other buffers and honors `inhibit-same-window`
    (dropped after a tab switch, where it would refer to the old tab),
    and declines if no workspace is current any more.  A display
    deferred while the user moved to another workspace lands in that
    one.
  - Outside workspaces, no action is returned and
    `agent-shell-display-action` applies.
- `agent-shell-deck-workspace-project` takes its project, in order:
  read (prefix argument); `project-current-directory-override`, which
  `project-switch-project` binds while running a command of
  `project-switch-commands`; the heading or session at point in a list
  (an empty list stands for the project it is filtered to, else reads:
  its directory says nothing about what it shows); the current buffer's
  directory; else read.  The scope is the deck's grouping root of that
  directory (`agent-shell-deck-location`), so a linked worktree opens
  its repository's workspace.  An agent started for a project without
  sessions goes to the project.el root of the directory (for a linked
  worktree, the worktree), else to the scope's root.  That agent is
  read before the tab is created and started after it, through the
  usual start path, so it lands in the new tab's main area.  The deck
  does not probe a remote directory chosen with `C-x p p` and refuses
  it, though project.el has contacted the host by then.
- Other lists mark projects that have a workspace tab in the selected
  frame (`agent-shell-deck-dashboard-heading-marker-function`); the
  marker is refreshed when lists are printed.
- No advice, no `display-buffer-alist` changes.  The only global hook
  is `tab-bar-tab-pre-close-functions`, added when a workspace is
  created and removed with the last workspace tab; it kills a scope's
  sidebar with that scope's last tab.
- Limitations: multiple frames and GUI focus behavior are not covered
  by the batch tests.  Moving a workspace tab to another frame runs the
  close hook first, so the sidebar is killed and comes back with the
  next workspace command.  Undoing the close of a project tab after
  reopening the project gives two tabs for one scope; the first is
  used.  `tab-bar-close-other-tabs` runs every pre-close hook before
  removing any tab, so the scope counts there are too high: a sidebar
  may outlive its tabs and the hook stays installed (both harmless
  until the next workspace command).  Killing a sidebar buffer by hand leaves its side window
  showing another buffer until the next workspace command.

## 5a. Dashboard layout and selection

- Sessions are grouped by the root of `project-current` for their
  directory, so a backend in `project-find-functions` (para.el's, for
  instance) decides the grouping as it does for `C-x p` commands, and
  submodules follow `project-vc-merge-submodules`.  One exception: a
  linked worktree, which project.el takes for a project of its own, is
  grouped under its repository.  Git state (directory, branch, linked
  worktree) is read from the `.git` entries, never by running git.
  Locations are cached per directory; remote directories get none.
- Columns are computed at every print for the narrowest window showing
  the list (`window-max-chars-per-line`), and recomputed from
  buffer-local `window-size-change-functions` and
  `window-buffer-change-functions`.  Width changes that resize no window
  (line numbers, text scaling) take effect at the next print.
- Each cell is cut to its column here, because `tabulated-list` leaves
  the last column alone and which column is last depends on the width.
- A sort key on a column the current layout leaves out is ignored for
  that print, not cleared.
- Only dashboards shown in a window are printed on an update; the
  others are marked stale and printed when a window shows them again
  (`window-buffer-change-functions`, which a tab switch runs).
  Printing erases the buffer, which would move the point that windows
  in other tabs, and `window-prev-buffers`, keep for it to the top.
- `tabulated-list-print` erases the buffer, so marks and folds are kept
  in buffer-local lists (pruned of dead sessions and projects) and drawn
  at each print: marks through `tabulated-list-printer`, folds by
  printing a folded group's heading only.  Headings carry the text
  property `agent-shell-deck-group` with `(ROOT)`.
- Commands acting on several sessions take their targets from
  `agent-shell-deck-targets-function`: marked sessions, else the
  project of a heading line, else the session at point.

## 6. Worktrees

- `agent-shell-deck-worktree-new`: new branch from a base (validated with
  `check-ref-format --branch` and `rev-parse --verify BASE^{commit}`), or
  an existing local or remote-tracking branch; path from
  `agent-shell-deck-worktree-location-function` (sibling directory by
  default), confirmed in the minibuffer.  Path and base follow
  `--end-of-options`.  The repository and the default base come from
  the session's own directory; a detached HEAD is offered as its
  commit, since `HEAD` would resolve in the main worktree.  Uncommitted
  changes are reported, counted before creating, for every worktree
  whose HEAD is the commit the new one starts from.  If the agent fails
  to start, the error names the worktree that was created.
- `agent-shell-deck-worktree-remove`: never the main worktree, never a
  path Git does not list as a worktree.  Refuses, before touching
  anything, a worktree Git would refuse or that would lose work:
  modified or untracked files (all of them, whatever
  `status.showUntrackedFiles` says), files under `.agent-shell/` even
  when ignored (agent-shell adds it to `.git/info/exclude`, which linked
  worktrees share), a lock, or submodules.  Otherwise names the sessions
  inside it in one confirmation, checks again (agents may write
  meanwhile), kills them, then runs `git worktree remove` without
  `--force`.  Other ignored files go with the worktree; branches are
  kept.
- `agent-shell-deck-worktree-status`: Magit if installed, else `vc-dir`.
- Git is run with an argument list, stdout and stderr kept apart, and
  the repository-local variables (`git rev-parse --local-env-vars`,
  such as `GIT_DIR` and `GIT_INDEX_FILE`) cleared.
- Not supported (user error): remote (TRAMP) directories, bare
  repositories, submodules and `--separate-git-dir` layouts.  The lists
  group a linked worktree of a bare repository under the bare
  repository's directory.
- Worktrees separate source trees.  They are not a security boundary.

## 7. Requirements

Emacs 30.1 (for `tabulated-list-groups` and `sort` with keyword
arguments), agent-shell 1.0.10.  No other
dependencies; Magit is used when present (`magit-status-setup-buffer`),
`vc-dir` otherwise.

## 8. Tested versions and coverage

Tested with GNU Emacs 31.1 and agent-shell 1.0.10 (acp 0.21.1,
shell-maker 0.98.5, from upstream checkouts), git 2.56.  Emacs 30.1 is
the declared minimum but was not available for testing; in particular, tab
parameters (which mark workspace tabs) are known to survive tab
switches, renames and `tab-bar-undo-close-tab` on 31.1 only.

`make test` runs four suites.  Unit and workspace tests replace the
agent-shell boundary with a fake.  Integration tests run the real
agent-shell against `test/mock-acp-agent.py`, a small ACP agent, and
are skipped without `python3`.  Worktree tests run real git in
temporary repositories.  `DEPS_DIR=/path make test` uses dependency
checkouts elsewhere; `make compile` treats warnings as errors and
`make lint` runs checkdoc and package-lint.

Not covered by the automated tests: multiple frames, GUI focus
handling, desktop notifications against a real notification server,
and the sidebar surviving Magit's full-frame display (only
`delete-other-windows` itself is tested).
