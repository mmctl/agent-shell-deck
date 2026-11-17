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
