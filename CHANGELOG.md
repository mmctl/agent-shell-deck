# Changelog

All notable changes to this project are documented here.  The format
follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## [Unreleased]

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
