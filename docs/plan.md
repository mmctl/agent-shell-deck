# Implementation plan

Settled 2026-11-17.  Design rationale is in `architecture.md`; this file
tracks the plan and its status.  Keep it current when the plan changes.

## Decisions

| # | Decision |
|---|----------|
| 1 | Package name `agent-shell-deck`, prefix `agent-shell-deck-` |
| 2 | Requires Emacs 30.1 (`tabulated-list-groups`) |
| 3 | Targets current agent-shell (0.96.1); no fallbacks for older releases |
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
