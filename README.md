# agent-shell-deck

A dashboard and workspace for supervising several
[agent-shell](https://github.com/xenodium/agent-shell) sessions at once.
It is a frontend only: agents and their protocol stay in agent-shell.

- **Dashboard**: every session with its state, title, branch, agent and
  model, grouped by project, updated from agent-shell's events (no
  polling).
- **Attention tracking**: permission requests, questions, failures and
  unreviewed turns; jump to the next session needing you, with a
  mode-line count and notifications.
- **Workspace** (optional): a tab with a session sidebar and the agents
  in the main area, tiled if you like; one per project if you want.
- **Git worktrees** (optional): start an agent on a new branch in its
  own worktree, remove the worktree when done.

## Requirements

- Emacs 30.1 or newer
- agent-shell 1.0.10 or newer, from MELPA
- Optional: Git 2.31 or newer for worktrees, Magit for status

## Installation

```elisp
(use-package agent-shell-deck
  :vc (:url "https://github.com/mmctl/agent-shell-deck" :rev :newest)
  :bind-keymap ("C-c d" . agent-shell-deck-command-map)
  :init
  (with-eval-after-load 'agent-shell
    (agent-shell-deck-mode 1)))
```

Or `M-x package-vc-install RET https://github.com/mmctl/agent-shell-deck`,
then bind `agent-shell-deck-command-map` and enable
`agent-shell-deck-mode` yourself.  Nothing is bound by default.

## Quick start

1. Start agents as usual (`M-x agent-shell`), or with `C-c d n`.
2. `C-c d d` opens the dashboard.  `RET` visits a session, `s` sends it a
   prompt, `C-h m` lists the other keys.
3. `C-c d j` jumps to the next session that needs you.
4. `C-c d w` opens the workspace tab; `C-c d p` opens the current
   project's.  Run either again to go back.

To open a project's workspace from project.el (`C-x p a`, and in the
`C-x p p` menu):

```elisp
(with-eval-after-load 'project
  (keymap-set project-prefix-map "a" #'agent-shell-deck-workspace-project)
  (add-to-list 'project-switch-commands
               '(agent-shell-deck-workspace-project "Agents") t))
```

Worktrees separate source trees; they are **not** a security boundary.

## Documentation

- [Manual](docs/manual.md): commands, session states, notifications,
  workspaces, worktrees, options and limitations.
- [Architecture](docs/architecture.md): design and the agent-shell
  internals used.
- [Changelog](CHANGELOG.md).

## Development

```sh
make deps   # clone agent-shell, acp.el, shell-maker, package-lint into .dev/
make all    # byte-compile, lint and test
```

## License

GPL-3.0-or-later.  See `LICENSE`.
