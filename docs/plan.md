# Implementation plan

Settled 2026-11-17.  Design rationale is in `architecture.md`; this file
tracks the plan and its status.  Keep it current when the plan changes.

## Decisions

| # | Decision |
|---|----------|
| 1 | Package name `agent-shell-deck`, prefix `agent-shell-deck-` |
| 2 | Requires Emacs 30.1 (`tabulated-list-groups`) |
| 3 | Targets current agent-shell (1.0.10); no fallbacks for older releases |
| 4 | Agent process exit detected with `add-function` on that process's sentinel |
| 5 | Worktree location customizable; default is a sibling directory `<repo>-worktrees/<branch>` |
| 6 | No buffer isolation in the workspace tab; sidebar is a side window |
| 7 | Functionality may overlap agent-shell-attention |
| 8 | Integration tests use a Python mock ACP agent; skipped without python3 |
| 9 | Dev tools (package-lint) live in the gitignored `.dev/` |
| 10 | GPL-3.0-or-later; Matthias Meijers <kernel@mmeijers.com>; URL placeholder `https://github.com/mmctl/agent-shell-deck` |
| 11 | Plan and design docs live in `docs/` |

Development dependencies are cloned from GitHub into `.dev/` (MELPA is
not reachable from the development sandbox; MELPA builds from the same
repositories).

## Phases

Each phase ends with: byte-compilation with warnings as errors,
checkdoc, package-lint, ERT, an independent review pass, fixes, one
commit.

1. **Core and dashboard** -- compat layer, session model, event
   tracking, attention marks and acknowledgement, shared commands,
   dashboard.  Tests: state derivation, event transitions,
   acknowledgement, sorting/grouping, rendering, killed/exited shells;
   integration tests with real agent-shell and the mock agent.
2. **Workspace** -- tab, sidebar, main-area display, tiling.  Tests: tab
   creation/reuse/cleanup, sidebar window parameters, tiling layout,
   focus.  (Multiple frames and GUI focus are not testable in batch and
   remain untested.)
3. **Worktrees and attention polish** -- worktree create/remove/launch,
   Magit or vc-dir hand-off, next-attention navigation, mode-line
   indicator, notifications.  Tests: git command construction against
   temporary repositories, failure paths (dirty tree, existing branch,
   branch checked out elsewhere, not a repository).
4. **Hardening and packaging** -- full review, README, CHANGELOG,
   LICENSE, compatibility statement, engineering report.

## Risks

- Upstream renames the private state keys (`:session :title`,
  `:client :process`); one column degrades, integration tests fail.
- Event names or payloads change; integration tests fail.
- User `display-buffer-alist` rules for agent-shell (dedicated windows)
  interacting with the workspace main window.
- agent-shell's deferred display under the `prompt` session strategy
  versus the workspace's display override.

## Status

- [x] Phase 1 (core and dashboard)
- [x] Phase 2 (workspace)
- [x] Phase 3 (worktrees; attention navigation, mode line and notifications landed in phase 1)
- [x] Phase 4 (hardening and packaging)

# Fleet management (0.2)

Settled 2026-11-25, after first use of 0.1.  Same phase discipline as
above.

## Problems found in 0.1

- The full dashboard's fixed columns put the title at column 119; the
  project appears three times per row (heading, Project column, default
  buffer name) and the agent twice.
- The 32-column sidebar shows a 10-column state word and a buffer name
  cut before its `<N>` suffix, so sessions of one project look alike;
  headings show the full root path before the count, which is cut off.
- Sessions needing attention are pulled out of their project into a
  separate group.  Commands act on one session at a time; a heading line
  has no meaning.
- One workspace per frame, recognized by tab name, with one global
  sidebar; per-project workspaces are impossible.
- Prompts cannot be sent from the deck.

## Decisions

| # | Decision |
|---|----------|
| 12 | Group strictly by project; no "Needs attention" group.  Projects sorted by name (stable); sessions by urgency within a project; headings show session and attention counts |
| 13 | Rows show the short session name, then the title, which takes the remaining width; the default `<Agent> Agent @ <project>` buffer name is shortened to `<Agent><N>`, user-chosen names are kept |
| 14 | Prompts are read in the minibuffer; no compose buffer |
| 15 | A target shell with unsent input at its prompt is skipped and reported, never merged |
| 16 | A busy target gets the prompt through `agent-shell-busy-submit-default-function` (queue by default) |
| 17 | The global workspace keeps listing projects that have their own workspace |
| 18 | Showing a session whose project has its own workspace tab switches to that tab |
| 19 | Workspace tabs are recognized by a tab parameter holding their scope, not by name |
| 20 | Keys: `m`/`u` mark (a heading marks its project), `U` unmark all, `TAB` fold the project at point, `S-TAB` fold all, `M-n`/`M-p` next/previous project, `s` send prompt, `w` project workspace |
| 21 | Bulk target rule: marked sessions, else the project on a heading line, else the session at point |

## Phases

5. **Layout** -- strict project groups, headings with counts, title-led
   rows, window-width-dependent columns, state glyphs in the sidebar.
6. **Marks and group operations** -- marks kept across redraws, target
   rule, folding, project navigation; kill, interrupt, acknowledge,
   restart, tile and peek act on targets.
7. **Send prompts** -- `s` to targets; skip drafts (test-first) and
   exited sessions; report the outcome.
8. **Per-project workspaces** -- scoped tabs and sidebars, `w`,
   routing to the owning tab, cleanup.
9. **Docs and review** -- architecture, final review.  README and
   CHANGELOG are updated in the phase that changes the behavior they
   describe.

## Risks

- `agent-shell--prompt-input` (private) is the only draft check; if it
  disappears, sending must refuse rather than risk merging a draft.
- Tab parameters surviving tab switches is verified on Emacs 31.1 only.
- Folding and marks must survive `tabulated-list-print`, which erases
  the buffer on every redraw.

## Status

- [x] Phase 5 (layout)
- [x] Phase 6 (marks and group operations)
- [x] Phase 7 (send prompts)
- [x] Phase 8 (per-project workspaces)
- [x] Phase 9 (docs and review)

# project.el integration

Settled 2026-11-25.  Same phase discipline as above.

## Problems

- `agent-shell-deck-workspace-project` ignores the project chosen by
  `project-switch-project` (`C-x p p`): it reads one of the projects
  that have sessions, defaulting to the current buffer's, so it cannot
  serve in `project-switch-commands` and cannot open a project without
  sessions.
- From a buffer inside a project it asks anyway, unlike `C-x p`
  commands, which act on the current project.
- `agent-shell-deck-command-map` has no key for it.

## Decisions

| # | Decision |
|---|----------|
| 22 | The project is, in order: read with a prefix argument; the one chosen by `project-switch-project`; in a session list, the one at point (an empty list stands for the project it is filtered to, else reads); the current buffer's; else read |
| 23 | The workspace root is the deck's grouping root of the chosen directory (a linked worktree opens its main repository); a new agent starts in the project.el root of that directory if the deck groups it under the workspace root (a linked worktree starts in the worktree), else in the workspace root (a submodule, which project.el merges into its parent) |
| 24 | Switching interactively to the workspace of a project without sessions asks for an agent first (quitting leaves no tab) and starts it in the new tab.  Programmatic calls never ask |
| 25 | Nothing is bound in `project-prefix-map` or `project-switch-commands`; the README shows the two lines.  `p` in `agent-shell-deck-command-map` |

## Phases

10. **project.el** -- the project lookup and empty-project start in
    `agent-shell-deck-workspace-project` (test-first), `p` in the
    command map, README, CHANGELOG, architecture.

## Risks

- `project-switch-commands` as a single command, which the tests use,
  is documented for Emacs 30 (NEWS.30) but run on 31.1 only; the README
  uses the list form.
- A user `agent-shell-display-action` with `inhibit-same-window` puts
  the started agent beside the dashboard instead of replacing it.

## Status

- [x] Phase 10 (project.el)

# Notifications

Settled 2026-11-26.  Per-kind routing of attention notifications and a
desktop backend, so agent-shell-attention is not needed next to the
deck.  Same phase discipline as above.

## Problems

- `agent-shell-deck-notify-function` receives the buffer and a fixed
  phrase ("permission requested", "turn complete").  Event kinds cannot
  be told apart without parsing the text, so they cannot be routed.
- No desktop backend.  Users write their own `notifications-notify`
  call or keep agent-shell-attention running, which duplicates the
  mode-line count and echo messages and advises private agent-shell
  functions.
- The text omits what upstream reports: the tool call needing
  permission, the question asked, a readable stop reason.
- A notifier that signals aborts `agent-shell-deck--handle-event` after
  the mark is set: `agent-shell-deck--changed` is not updated and no
  update is scheduled, so lists and the mode line stay stale until the
  next event.  `agent-shell-deck--on-exit` has the same flaw.
- Nothing reminds the user of a permission request or question left
  unanswered.

## Decisions

| # | Decision |
|---|----------|
| 26 | Notification kinds: `permission`, `input`, `unread`, `failed`, `exited`, `reminder` |
| 27 | `agent-shell-deck-notifiers`: alist from kind to a list of notifier functions, each called with BUFFER, KIND and DETAIL (one line, or nil).  A kind absent from the alist is not notified.  Replaces `agent-shell-deck-notify-function`; no alias |
| 28 | Default routing: `permission`, `input`, `failed`, `exited` and `reminder` to echo and desktop; `unread` to echo only.  The desktop entries are included only when Emacs has D-Bus support (`dbusbind`) |
| 29 | Built-in notifiers `agent-shell-deck-notify-echo` (new signature) and `agent-shell-deck-notify-desktop`; public `agent-shell-deck-notification-text` (KIND DETAIL) formats the one-line text both use, for user notifiers too |
| 30 | Watching a session (its shell or viewport in the selected window of a focused frame) suppresses all its notifications, as now |
| 31 | Each notifier call is guarded; an error is reported with `display-warning` naming the notifier, the kind and the session, and the event handler always finishes |
| 32 | Details: `permission` the tool call's title and kind; `input` the first line of the question; `unread` a readable stop reason (none for `end_turn`); `failed` the error message.  The `unread` and `failed` details are also the mark detail shown in the lists |
| 33 | Reminder: one per permission request or question, after `agent-shell-idle-timeout` seconds for its event (upstream's option, read through its public resolver `agent-shell-idle-timeout`), sent only if the request is still pending.  The deck runs its own one-shot timer: upstream's `idle` event is cancelled by any `tool-call-update`, including updates for other tool calls arriving while the request waits |
| 34 | Desktop notifications use `notifications-notify` (freedesktop D-Bus), loaded on first use.  They are shown only while no Emacs frame has focus (`agent-shell-deck-notify-desktop-unfocused-only`, default t); a frame counts as focused only when `frame-focus-state` returns `t` |
| 35 | One popup per session: a new one replaces the session's previous one (`:replaces-id`) |
| 36 | The popup's default action visits the session through `agent-shell-deck--show`, so it switches to the session's workspace tab, and raises that frame |
| 37 | A popup is closed when its session stops needing attention (acknowledged, answered, new input submitted) or is killed, checked in the coalesced update; all are closed when `agent-shell-deck-mode` is turned off.  A popup the user dismissed is forgotten through `:on-close` |
| 38 | Urgency `normal` for every kind; `critical` would show through do-not-disturb |
| 39 | Popup bodies are escaped for markup (`&`, `<`, `>`) when the server announces `body-markup` |
| 40 | No alert.el dependency.  The README documents the notifier signature for other backends |

Private access added (fail soft: the notification is sent without a
detail; recorded in `architecture.md`):

- the tool call's `:title` and `:kind` inside the `:tool-call` value of
  `permission-request` (the value is documented, its structure is not);
- `:message` of `elicitation-request` (the event is not listed in the
  `agent-shell-subscribe-to` docstring).

## Phases

11. **Notifier errors** -- test first: a signalling notifier leaves
    `agent-shell-deck--changed` current and an update scheduled, for an
    agent event and for process exit; then guard the call (decision
    31).  Own commit.
12. **Kinds and routing** -- decisions 26-33.
    - `agent-shell-deck.el`: notification section (kinds, text,
      dispatch, echo notifier, reminder timers); event handler and exit
      handler send kinds and details; `agent-shell-deck-notify-function`
      deleted.
    - `agent-shell-deck-compat.el`: accessors for the tool-call label,
      the question and the idle timeout.
    - Tests: routing per kind, absent kind, several notifiers for one
      kind, watched suppression, detail text for each kind (missing
      tool-call title, unknown stop reason, multi-line question),
      reminder sent while pending and not after the answer, for a
      killed buffer or with the mode off.  `run-at-time` is stubbed to
      capture the reminder.  Integration: the mock agent's permission
      request is notified as `touch file (execute)`.
    - README (options table, notifications section), CHANGELOG,
      architecture.
13. **Desktop** -- decisions 34-39 in `agent-shell-deck.el`.
    - Tests, with `notifications-notify` and
      `notifications-close-notification` stubbed (external D-Bus
      service): focus gating with focused, unfocused and `unknown`
      frames; one id per session reused as `:replaces-id`; closing on
      acknowledge, answer, input, kill and mode off; forgetting a
      dismissed popup; the action visits the session; markup escaping;
      the default routing without `dbusbind`.
    - README, CHANGELOG, architecture.

Each phase ends with `make compile lint test` (output reported), a
review pass, fixes, one commit.

## Not verifiable here

The sandbox has no notification server.  To be checked by hand in the
Emacs daemon with a GUI frame:

- a permission request in an unfocused Emacs shows a popup; with Emacs
  focused it does not;
- clicking the popup shows the session and raises its frame (Wayland);
- answering the request in Emacs withdraws the popup;
- a second event for the same session replaces the popup instead of
  stacking.

## Risks

- Raising the frame from a popup click may fail on Wayland:
  notifications.el ignores the `ActivationToken` signal, so the
  compositor may refuse the focus change.  The session is still
  displayed.
- A TTY frame without focus reporting has focus state `unknown`, which
  counts as unfocused: popups appear while Emacs is used in that
  terminal.
- Without a running notification server every desktop notification
  fails and is reported (decision 31) until the user removes the
  desktop notifier from the routing.
- Servers that ignore `:replaces-id` or actions stack popups or ignore
  clicks; nothing breaks.
- Upstream changes to the tool-call structure or the elicitation
  payload drop the detail; the integration test catches the former,
  nothing catches the latter (the mock agent sends no elicitation).

## Unsure

- The popup action displays the session from the selected frame.  In a
  daemon with no client frame that is the invisible initial frame; the
  plan has the action report that no frame can show the session rather
  than create one.

## Status

- [x] Phase 11 (notifier errors)
- [x] Phase 12 (kinds and routing)
- [x] Phase 13 (desktop)

# Grouping by project.el

Settled 2026-12-15.  Same phase discipline as above.

## Problems

- The grouping root came from Git first and project.el only outside
  Git, so a project backend in `project-find-functions` (such as
  para.el's, prepended) that claims a directory containing repositories
  was ignored: each nested repository was its own group and workspace.
- Submodules were listed on their own, while project.el merges them
  into their parent by default; `agent-shell-deck-workspace--start-directory`
  worked around the disagreement.

## Decisions

| # | Decision |
|---|----------|
| 40 | The grouping root and name are those of `project-current`.  Git, read from files as before, supplies the Git directory, the branch and the linked worktree only |
| 41 | Exception: when project.el's root is a linked worktree's top (project.el takes each linked worktree for a project of its own), the root is the worktree's repository, so agents on one repository stay together.  A worktree inside a project that a backend roots higher keeps that root |
| 42 | Submodules follow `project-vc-merge-submodules`: by default they group under, and open the workspace of, their parent |
| 43 | A new agent starts in the project.el root of the chosen directory (a linked worktree's own top), else the workspace root |

## Phases

14. **project.el grouping** -- test first: a backend claiming a
    directory with a nested repository and worktree; a submodule; Git
    without a project backend; the workspace of each.  Then
    `agent-shell-deck--compute-location`, the start directory,
    architecture, README, CHANGELOG.

## Risks

- Location lookup now runs every `project-find-functions` entry once
  per new directory (cached).  project.el's VC backend and para.el's
  finder only read the file system (no processes started in a probe
  with both); a user backend that runs processes would run them inside
  the update timer.
- Changing project backends at runtime takes effect after
  `agent-shell-deck-refresh`, as any other location change.

## Status

- [x] Phase 14 (project.el grouping)

# Viewport interaction

Settled 2026-12-17.  Same phase discipline as above.

## Problems

- With `agent-shell-prefer-viewport-interaction`, agent-shell's own
  commands show a session's viewport, but every display path of the
  deck (visit, next, notification clicks, `o`, `C-o`, peek, tile, add,
  workspace, start) showed the shell.
- Renaming a shell (`agent-shell-deck-rename`) left its viewport under
  the old name, which no longer resolves to the shell.

## Decisions

| # | Decision |
|---|----------|
| 44 | The deck follows agent-shell's option and has none of its own.  With it on, every display path shows the session's viewport, creating it if missing, also when the shell is visible already |
| 45 | Routing to a project's workspace tab is decided from the shell buffer; the viewport is what is displayed |
| 46 | A new agent is started as agent-shell does for a new shell with the option on: started without display, then its viewport shown once the session is ready (after the session choice when resuming), without the current buffer's context |
| 47 | Renaming a shell renames its viewport along |
| 48 | The private upstream functions this needs (`agent-shell-viewport--buffer`, `agent-shell--start`, `agent-shell--display-viewport-when-ready`) are guarded; without them the deck shows the shell.  A viewport the deck creates is made as `agent-shell-toggle` makes one (`agent-shell-viewport--buffer` alone) |

## Phases

15. **Viewport interaction** -- test first: visit, other-window, peek,
    tile, add and the workspace's first buffer with the option on and
    off, routing from a viewport, add recognizing a viewport; against
    agent-shell, viewport creation, start and rename.  Then compat,
    core, workspace, architecture (private uses), README, CHANGELOG.

## Risks

- Three more private upstream functions; a change upstream falls back
  to showing the shell rather than failing.
- Visiting a session with the option on creates its viewport buffer;
  it is killed with the shell.
- agent-shell's own `agent-shell-rename-buffer` still orphans the
  viewport (upstream).

## Status

- [x] Phase 15 (viewport interaction)
