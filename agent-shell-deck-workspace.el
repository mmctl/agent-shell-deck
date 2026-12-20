;;; agent-shell-deck-workspace.el --- Tab-bar workspace for agent-shell-deck -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Matthias Meijers

;; Author: Matthias Meijers <kernel@mmeijers.com>
;; URL: https://github.com/mmctl/agent-shell-deck
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Optional tabs dedicated to agents: a compact session list in a side
;; window and agent shells in the main area, one at a time or tiled.
;; One workspace lists every session; a project can also have a
;; workspace of its own.
;;
;; While a workspace tab is current, sessions opened through
;; agent-shell-deck (from the sidebar, the dashboard, or
;; `agent-shell-deck-next') are shown in its main area, and sessions of
;; a project with a workspace switch to that tab.  Nothing else about
;; window management changes: other buffers display as usual.

;;; Code:

(require 'agent-shell-deck)
(require 'agent-shell-deck-dashboard)
(require 'project)
(require 'tab-bar)

(defcustom agent-shell-deck-workspace-tab-name "Agents"
  "Name of the workspace tab listing every session.
A project workspace is named after it and the project, as in
\"Agents: my-project\".  Workspace tabs are recognized by a tab
parameter, not by name, so they can be renamed."
  :type 'string
  :group 'agent-shell-deck)

(defcustom agent-shell-deck-workspace-sidebar-side 'left
  "Side of the frame the workspace sidebar is shown on."
  :type '(choice (const left) (const right))
  :group 'agent-shell-deck)

(defcustom agent-shell-deck-workspace-sidebar-width 32
  "Width of the workspace sidebar, in columns."
  :type 'natnum
  :group 'agent-shell-deck)

(defconst agent-shell-deck-workspace--sidebar-name "*Agent Deck Sidebar*"
  "Name of the sidebar buffer of the workspace listing every session.")

;;;; Tabs

;; A workspace tab carries its scope in the tab parameter
;; `agent-shell-deck-scope': `all' for the workspace listing every
;; session, or the root of the project a project workspace is for.
;; tab-bar keeps unknown tab parameters across tab switches, renames
;; and `tab-bar-undo-close-tab'.

(defun agent-shell-deck-workspace--scope (tab)
  "Return the scope of TAB if it is a workspace tab, else nil."
  (alist-get 'agent-shell-deck-scope (cdr tab)))

(defun agent-shell-deck-workspace--current-scope (&optional frame)
  "Return the scope of the current tab of FRAME, or nil if no workspace."
  (agent-shell-deck-workspace--scope
   (assq 'current-tab (funcall tab-bar-tabs-function frame))))

(defun agent-shell-deck-workspace--tab (&optional scope frame)
  "Return the workspace tab of FRAME for SCOPE, by default `all', or nil."
  (let ((scope (or scope 'all)))
    (seq-find (lambda (tab) (equal (agent-shell-deck-workspace--scope tab) scope))
              (funcall tab-bar-tabs-function frame))))

(defun agent-shell-deck-workspace-active-p (&optional frame)
  "Return non-nil if the current tab of FRAME is a workspace."
  (and (agent-shell-deck-workspace--current-scope frame) t))

(defun agent-shell-deck-workspace--set-scope (scope)
  "Make the current tab the workspace for SCOPE."
  (setf (alist-get 'agent-shell-deck-scope
                   (cdr (assq 'current-tab (funcall tab-bar-tabs-function))))
        scope))

(defun agent-shell-deck-workspace--select-tab (tab)
  "Make TAB, a tab of the selected frame, the current one."
  (unless (eq (car tab) 'current-tab)
    (tab-bar-select-tab (1+ (seq-position (funcall tab-bar-tabs-function) tab)))))

(defun agent-shell-deck-workspace--count-tabs (&optional scope)
  "Return the number of workspace tabs for SCOPE across all frames.
Without SCOPE, count every workspace tab."
  (seq-reduce (lambda (count frame)
                (+ count (seq-count (lambda (tab)
                                      (let ((tab-scope (agent-shell-deck-workspace--scope tab)))
                                        (and tab-scope (or (null scope) (equal tab-scope scope)))))
                                    (funcall tab-bar-tabs-function frame))))
              (frame-list) 0))

(defun agent-shell-deck-workspace--before-tab-close (tab only)
  "Kill the sidebar of TAB if it is the last workspace tab for its scope.
ONLY is non-nil when TAB is the frame's only tab, which is not closed.
Stop watching tab closes with the last workspace tab."
  (when-let* ((scope (and (not only) (agent-shell-deck-workspace--scope tab))))
    (when (<= (agent-shell-deck-workspace--count-tabs scope) 1)
      (when-let* ((sidebar (agent-shell-deck-workspace--find-sidebar scope)))
        (kill-buffer sidebar)))
    (when (<= (agent-shell-deck-workspace--count-tabs) 1)
      (remove-hook 'tab-bar-tab-pre-close-functions
                   #'agent-shell-deck-workspace--before-tab-close))
    ;; Headings in other lists mark projects with a workspace tab.
    (agent-shell-deck--schedule-update)))

(defun agent-shell-deck-workspace--heading-marker (root)
  "Return \"[tab]\" if the project at ROOT has a workspace tab in this frame.
Not shown in that project's own sidebar, which lists nothing else."
  (when (and root
             (not agent-shell-deck-dashboard--root)
             (agent-shell-deck-workspace--tab root))
    "[tab]"))

(setq agent-shell-deck-dashboard-heading-marker-function
      #'agent-shell-deck-workspace--heading-marker)

;;;; Windows

(defun agent-shell-deck-workspace--main-windows (&optional frame)
  "Return the live non-side windows of FRAME in cyclic order."
  (seq-remove (lambda (w) (window-parameter w 'window-side))
              (window-list frame 'no-minibuf (frame-first-window frame))))

(defun agent-shell-deck-workspace--sidebar-window (&optional frame)
  "Return the side window showing a workspace sidebar in FRAME, or nil.
A sidebar buffer shown in an ordinary window does not count."
  (seq-find (lambda (w)
              (and (window-parameter w 'window-side)
                   (provided-mode-derived-p (buffer-local-value 'major-mode (window-buffer w))
                                            'agent-shell-deck-workspace-sidebar-mode)))
            (window-list frame 'no-minibuf)))

(defun agent-shell-deck-workspace--pick-window (buffer alist)
  "Return the main-area window to show BUFFER in, per ALIST, or nil.
Prefer the selected window, then the most recently used one.  Windows
dedicated to another buffer are skipped, and so is the selected window
if ALIST has a non-nil `inhibit-same-window' entry."
  (let ((candidates
         (seq-filter
          (lambda (w)
            (and (or (not (window-dedicated-p w)) (eq (window-buffer w) buffer))
                 (not (and (alist-get 'inhibit-same-window alist)
                           (eq w (selected-window))))))
          (agent-shell-deck-workspace--main-windows))))
    (or (car (memq (selected-window) candidates))
        (car (sort candidates (lambda (a b) (> (window-use-time a) (window-use-time b))))))))

(defun agent-shell-deck-workspace--root-of (buffer)
  "Return the project root of the directory of BUFFER, or nil."
  (agent-shell-deck-location-root
   (agent-shell-deck-location (buffer-local-value 'default-directory buffer))))

(defun agent-shell-deck-workspace-display-in-main (buffer alist)
  "Display BUFFER in a workspace main area; a `display-buffer' action.
If ALIST has an `agent-shell-deck-tab' entry, first switch to that tab,
reusing a window that shows BUFFER there.  Use the main area only if
the current tab is a workspace; otherwise do nothing, so a display
deferred past a tab switch follows the user's usual rules.  When no
main-area window may be used (all dedicated, or only the selected one
while `inhibit-same-window' is requested), split one to the right."
  (when-let* ((tab (alist-get 'agent-shell-deck-tab alist)))
    (agent-shell-deck-workspace--select-tab tab)
    ;; `inhibit-same-window' was about the window selected before.
    (setq alist (assq-delete-all 'inhibit-same-window (copy-sequence alist))))
  (when (agent-shell-deck-workspace-active-p)
    (if-let* ((window (or (get-buffer-window buffer)
                          (agent-shell-deck-workspace--pick-window buffer alist))))
        (display-buffer-use-some-window
         buffer (cons (cons 'some-window (lambda (&rest _) window)) alist))
      (when-let* ((target (car (agent-shell-deck-workspace--main-windows))))
        (display-buffer-in-direction
         buffer (append `((direction . right) (window . ,target)) alist))))))

(defun agent-shell-deck-workspace--display-action (buffer)
  "Return the action for showing session BUFFER in a workspace, or nil.
If BUFFER's project has a workspace tab in this frame other than the
current one, the action switches to it.  BUFFER is nil when not known
yet, as when starting a session: such displays may come later or
several at once, so they never switch tabs.  Otherwise, the action
uses the main area while a workspace tab is current."
  (let* ((root (and buffer (agent-shell-deck-workspace--root-of buffer)))
         (owner (and root (agent-shell-deck-workspace--tab root))))
    (cond
     ((and owner (not (eq (car owner) 'current-tab)))
      `((agent-shell-deck-workspace-display-in-main)
        (agent-shell-deck-tab . ,owner)))
     ((agent-shell-deck-workspace-active-p)
      '((display-buffer-reuse-window agent-shell-deck-workspace-display-in-main)
        (reusable-frames . nil))))))

(add-hook 'agent-shell-deck-display-action-functions
          #'agent-shell-deck-workspace--display-action)

;;;; Sidebar

(defvar-keymap agent-shell-deck-workspace-sidebar-mode-map
  :doc "Keymap for `agent-shell-deck-workspace-sidebar-mode'."
  :parent agent-shell-deck-dashboard-mode-map
  "SPC" #'agent-shell-deck-workspace-peek
  "T"   #'agent-shell-deck-workspace-tile
  "+"   #'agent-shell-deck-workspace-add)

(define-derived-mode agent-shell-deck-workspace-sidebar-mode
  agent-shell-deck-dashboard-mode "Agent-Deck-Sidebar"
  "Compact session list shown in an agent workspace.
\\{agent-shell-deck-workspace-sidebar-mode-map}"
  :group 'agent-shell-deck
  (setq agent-shell-deck-dashboard--compact t))

(defun agent-shell-deck-workspace--find-sidebar (scope)
  "Return the live sidebar buffer for SCOPE, or nil."
  (seq-find (lambda (buffer)
              (and (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                            'agent-shell-deck-workspace-sidebar-mode)
                   (equal (or (buffer-local-value 'agent-shell-deck-dashboard--root buffer)
                              'all)
                          scope)))
            (buffer-list)))

(defun agent-shell-deck-workspace--project-name (root)
  "Return the display name of the project at ROOT."
  (or (agent-shell-deck-location-name (agent-shell-deck-location root))
      (abbreviate-file-name root)))

(defun agent-shell-deck-workspace--sidebar-buffer (&optional scope)
  "Return the sidebar buffer for SCOPE, by default `all', creating it if needed.
The sidebar of a project lists its sessions only, and new sessions
started from it default to the project."
  (let ((scope (or scope 'all)))
    (or (agent-shell-deck-workspace--find-sidebar scope)
        (with-current-buffer
            (get-buffer-create
             (if (eq scope 'all)
                 agent-shell-deck-workspace--sidebar-name
               (generate-new-buffer-name
                (format "*Agent Deck Sidebar: %s*"
                        (agent-shell-deck-workspace--project-name scope)))))
          (agent-shell-deck-workspace-sidebar-mode)
          (unless (eq scope 'all)
            (setq agent-shell-deck-dashboard--root scope
                  default-directory scope))
          (agent-shell-deck-dashboard--print)
          (current-buffer)))))

(defun agent-shell-deck-workspace-show-sidebar (&optional scope)
  "Show the sidebar for SCOPE in the selected frame and return its window.
SCOPE defaults to that of the current tab, else `all'."
  ;; Also re-armed here: the hook is dropped with the last workspace tab,
  ;; and a tab can come back (`tab-bar-undo-close-tab') without passing
  ;; through workspace creation.
  (add-hook 'tab-bar-tab-pre-close-functions
            #'agent-shell-deck-workspace--before-tab-close)
  (let* ((buffer (agent-shell-deck-workspace--sidebar-buffer
                  (or scope (agent-shell-deck-workspace--current-scope) 'all)))
         (window (agent-shell-deck-workspace--sidebar-window)))
    (when (and window (not (eq (window-buffer window) buffer)))
      (delete-window window)
      (setq window nil))
    (when-let* ((window (or window
                            (display-buffer-in-side-window
                             buffer
                             `((side . ,agent-shell-deck-workspace-sidebar-side)
                               (slot . 0)
                               (window-width . ,agent-shell-deck-workspace-sidebar-width)
                               (dedicated . t)
                               (preserve-size . (t . nil))
                               (window-parameters . ((no-delete-other-windows . t))))))))
      ;; Fit the list to the window and show current headings right away,
      ;; not at the next update.
      (with-current-buffer buffer
        (agent-shell-deck-dashboard--print))
      window)))

(defun agent-shell-deck-workspace--sessions (scope)
  "Return the sessions a workspace for SCOPE lists."
  (seq-filter (lambda (s)
                (or (eq scope 'all)
                    (equal (agent-shell-deck-location-root
                            (agent-shell-deck-session-location s))
                           scope)))
              (agent-shell-deck-sessions)))

(defun agent-shell-deck-workspace--initial-buffer (scope)
  "Return the buffer to show in the main area of a new workspace for SCOPE.
The most urgent session needing attention, else the most recently used
session, else nil: the sidebar already says there is none."
  (let ((sessions (agent-shell-deck-workspace--sessions scope)))
    (when-let* ((session (or (car (agent-shell-deck-sort-sessions
                                   (seq-filter #'agent-shell-deck-session-attention-p
                                               sessions)))
                             (car sessions))))
      (agent-shell-deck-compat-view-buffer (agent-shell-deck-session-buffer session)))))

;;;; Commands

(defun agent-shell-deck-workspace--open (scope name)
  "Switch to the workspace tab for SCOPE, creating it under NAME if needed.
If it is the current tab already, switch to the most recently used
other tab instead, unless its sidebar is gone (the tab was brought back
with `tab-bar-undo-close-tab'): then show the sidebar.  A new workspace
listing every session, while there is none, offers to restore those
open when Emacs last exited, into its main area."
  (agent-shell-deck--ensure-mode)
  (let ((tab (agent-shell-deck-workspace--tab scope)))
    (cond
     ((and tab (eq (car tab) 'current-tab))
      (if (agent-shell-deck-workspace--find-sidebar scope)
          (tab-bar-switch-to-recent-tab)
        ;; Back through `tab-bar-undo-close-tab': the close killed the
        ;; sidebar.
        (agent-shell-deck-workspace-show-sidebar scope)
        (agent-shell-deck--schedule-update)))
     (tab
      (agent-shell-deck-workspace--select-tab tab)
      (agent-shell-deck-workspace-show-sidebar scope))
     (t
      (let ((buffer (agent-shell-deck-workspace--initial-buffer scope)))
        (tab-bar-new-tab)
        ;; The new tab may start from a side window (a compilation popup,
        ;; say), which cannot become the only window.
        (select-window (or (car (agent-shell-deck-workspace--main-windows))
                           (user-error "No main window in this frame")))
        (delete-other-windows)
        ;; Not `switch-to-buffer': with `switch-to-buffer-obey-display-actions'
        ;; the user's rules could send the shell to another window.
        (when buffer
          (set-window-buffer (selected-window) buffer))
        (set-window-dedicated-p (selected-window) nil)
        (tab-bar-rename-tab name)
        (agent-shell-deck-workspace--set-scope scope)
        (agent-shell-deck-workspace-show-sidebar scope)
        (when (and (eq scope 'all) (not (agent-shell-deck-compat-buffers)))
          (let ((display-buffer-overriding-action
                 (or (agent-shell-deck--display-action) display-buffer-overriding-action)))
            (agent-shell-deck-compat-restore-saved)))
        ;; Headings in other lists mark projects with a workspace tab.
        (agent-shell-deck--schedule-update))))))

;;;###autoload
(defun agent-shell-deck-workspace ()
  "Switch to the agent workspace tab listing every session, or back from it.
Creates the tab on first use, with the session sidebar and the most
urgent session.  When it is current, switch to the most recently used
other tab."
  (interactive)
  (agent-shell-deck-workspace--open 'all agent-shell-deck-workspace-tab-name))

(defun agent-shell-deck-workspace--choose-project ()
  "Read one of the projects that have sessions and return its root.
The project of the current buffer is the default."
  (let* ((roots (seq-uniq (delq nil (mapcar (lambda (s)
                                              (agent-shell-deck-location-root
                                               (agent-shell-deck-session-location s)))
                                            (agent-shell-deck-sessions)))))
         (choices (mapcar (lambda (root)
                            (cons (format "%s  %s"
                                          (agent-shell-deck-workspace--project-name root)
                                          (abbreviate-file-name root))
                                  root))
                          roots))
         (current (agent-shell-deck-workspace--root-of (current-buffer))))
    (unless roots
      (user-error "No agent-shell sessions in any project"))
    (cdr (assoc (completing-read "Project workspace: " choices nil t nil nil
                                 (car (rassoc current choices)))
                choices))))

(defun agent-shell-deck-workspace--start-directory (directory root)
  "Return the directory to start an agent in for DIRECTORY.
That is the project.el root of DIRECTORY, which for a linked worktree is
the worktree; ROOT, the root the deck groups DIRECTORY under, if
project.el finds no project."
  (if-let* ((project (project-current nil directory)))
      (file-name-as-directory (expand-file-name (project-root project)))
    root))

(defun agent-shell-deck-workspace--read-project (&optional choose)
  "Return (ROOT . DIRECTORY) for `agent-shell-deck-workspace-project'.
ROOT is the root the deck groups the project's sessions under; DIRECTORY
is where a new agent for it starts.  With CHOOSE non-nil, read one of
the projects that have sessions.  Otherwise use the project chosen by
`project-switch-project', else in a session list the project at point,
else the project of the current buffer, else read one.  A session list
with nothing at point stands for the project it is filtered to, if any;
otherwise read one, as its directory says nothing about what it shows."
  (let ((chosen project-current-directory-override))
    (cond
     (choose
      (let ((root (agent-shell-deck-workspace--choose-project)))
        (cons root root)))
     (chosen
      (let ((root (or (agent-shell-deck-location-root (agent-shell-deck-location chosen))
                      (user-error "No project workspace for %s: not in a local project"
                                  chosen))))
        (cons root (agent-shell-deck-workspace--start-directory chosen root))))
     (agent-shell-deck-session-at-point-function
      (let ((root (if-let* ((group (agent-shell-deck-dashboard--group-at-point)))
                      (or (car group)
                          (user-error "Sessions outside any project have no project workspace"))
                    (or agent-shell-deck-dashboard--root
                        (agent-shell-deck-workspace--choose-project)))))
        (cons root root)))
     ((when-let* ((root (agent-shell-deck-workspace--root-of (current-buffer))))
        (cons root (agent-shell-deck-workspace--start-directory default-directory root))))
     (t
      (let ((root (agent-shell-deck-workspace--choose-project)))
        (cons root root))))))

;;;###autoload
(defun agent-shell-deck-workspace-project (root &optional directory config)
  "Switch to the workspace tab of the project at ROOT, or back from it.
Creates the tab on first use, with a sidebar listing the project's
sessions and its most urgent one.  Its sessions shown through
agent-shell-deck from any tab then switch to it, though sessions being
started or restarted are shown where they would be anyway.  With CONFIG
non-nil, on switching to the tab, start an agent with CONFIG in it, in
DIRECTORY, by default ROOT.

Interactively, use the project chosen by `project-switch-project', so
this command can be one of `project-switch-commands'; else the project
at point in a session list; else the project of the current buffer;
else read one of the projects that have sessions.  With a prefix
argument, always read one.  When switching to a project without
sessions, first read an agent to start there, in the project.el root of
the chosen directory: for a linked Git worktree, the worktree, while ROOT
is its repository."
  (interactive
   (pcase-let ((`(,root . ,directory)
                (agent-shell-deck-workspace--read-project current-prefix-arg)))
     (list root directory
           (and (not (eq (car (agent-shell-deck-workspace--tab root)) 'current-tab))
                (not (agent-shell-deck-workspace--sessions root))
                (agent-shell-deck-compat-select-config
                 (format "Start agent in %s: " (abbreviate-file-name directory)))))))
  (let* ((root (file-name-as-directory (expand-file-name root)))
         (name (agent-shell-deck-workspace--project-name root)))
    (agent-shell-deck-workspace--open
     root (format "%s: %s" agent-shell-deck-workspace-tab-name name))
    (when (and config (equal (agent-shell-deck-workspace--current-scope) root))
      (condition-case err
          (agent-shell-deck--start (or directory root) config nil)
        (error
         (user-error "Opened the workspace of %s, but the agent did not start: %s"
                     name (error-message-string err)))))))

;;;###autoload
(defun agent-shell-deck-workspace-close ()
  "Close the current workspace tab, or else this frame's main workspace.
The main workspace is the one listing every session.
Agent sessions keep running.  A sidebar is killed with the last
workspace tab for its scope, however that tab is closed."
  (interactive)
  (let ((tab (or (and (agent-shell-deck-workspace-active-p)
                      (assq 'current-tab (funcall tab-bar-tabs-function)))
                 (agent-shell-deck-workspace--tab 'all)
                 (user-error "No agent workspace in this frame"))))
    (tab-bar-close-tab (1+ (seq-position (funcall tab-bar-tabs-function) tab)))))

;;;###autoload
(defun agent-shell-deck-workspace-toggle-sidebar ()
  "Show or hide the sidebar in the workspace."
  (interactive)
  (unless (agent-shell-deck-workspace-active-p)
    (user-error "Not in an agent workspace tab"))
  (if-let* ((window (agent-shell-deck-workspace--sidebar-window)))
      (delete-window window)
    (agent-shell-deck-workspace-show-sidebar)))

(defun agent-shell-deck-workspace-peek ()
  "Show sessions in the main area, keeping the selected window selected.
In a session list, show the marked sessions, else the project of a
heading line, else the session at point; several sessions are tiled.
Sessions are shown in this tab even if their project has a workspace
tab, which would take the selection away."
  (interactive)
  (let ((buffers (agent-shell-deck--targets "Show session: ")))
    (if (cdr buffers)
        (save-selected-window
          (agent-shell-deck-workspace-tile buffers))
      (agent-shell-deck--display-other-window (car buffers)))))

(defun agent-shell-deck-workspace--split-evenly (window count direction)
  "Split WINDOW into COUNT equal windows along DIRECTION.
DIRECTION is `right' or `below'.  Return the windows in order."
  (let ((windows (list window)))
    (cl-loop for remaining from count downto 2
             for current = (car windows)
             for size = (/ (if (eq direction 'right)
                               (window-total-width current)
                             (window-total-height current))
                           remaining)
             do (push (split-window current size direction) windows))
    (nreverse windows)))

(defun agent-shell-deck-workspace--grid-shape (count)
  "Return (COLUMNS . ROWS) of the grid for COUNT windows."
  (let ((columns (ceiling (sqrt count))))
    (cons columns (ceiling count columns))))

(defun agent-shell-deck-workspace--grid (window buffers)
  "Split WINDOW into a grid and show BUFFERS in it, filled row by row."
  (pcase-let* ((`(,columns . ,rows) (agent-shell-deck-workspace--grid-shape
                                      (length buffers)))
               (grid (mapcar (lambda (column)
                               (agent-shell-deck-workspace--split-evenly column rows 'below))
                             (agent-shell-deck-workspace--split-evenly
                              window columns 'right))))
    (dotimes (row rows)
      (dolist (column grid)
        (let ((cell (nth row column))
              (buffer (pop buffers)))
          (if buffer
              (set-window-buffer cell buffer)
            (delete-window cell)))))))

(defun agent-shell-deck-workspace--check-fits (area count)
  "Signal a user error unless COUNT windows fit in window AREA."
  (pcase-let ((`(,columns . ,rows) (agent-shell-deck-workspace--grid-shape count)))
    (unless (and (>= (window-total-width area) (* columns window-min-width))
                 (>= (window-total-height area) (* rows window-min-height)))
      (user-error "Cannot tile %d sessions in a %dx%d area"
                  count (window-total-width area) (window-total-height area)))))

;;;###autoload
(defun agent-shell-deck-workspace-tile (buffers)
  "Show BUFFERS side by side in the main area of the selected frame.
Interactively, with a numeric prefix argument N, tile the N most urgent
sessions; in a session list, the marked sessions, else the project of a
heading line, else the session at point; elsewhere, read them.

The main area is replaced; the sidebar, and other side windows with the
`no-delete-other-windows' parameter, are kept."
  (interactive
   (list (let ((sessions (agent-shell-deck-sort-sessions
                          (if (derived-mode-p 'agent-shell-deck-dashboard-mode)
                              (agent-shell-deck-dashboard--listed (agent-shell-deck-sessions))
                            (agent-shell-deck-sessions)))))
           (unless sessions
             (user-error "No agent-shell sessions"))
           (cond
            (current-prefix-arg
             (mapcar #'agent-shell-deck-session-buffer
                     (seq-take sessions (prefix-numeric-value current-prefix-arg))))
            (agent-shell-deck-targets-function
             (agent-shell-deck--targets "Tile sessions: "))
            (t
             (mapcar #'get-buffer
                     (completing-read-multiple
                      "Tile sessions: " (mapcar #'agent-shell-deck-session-name sessions)
                      nil t)))))))
  (let ((buffers (seq-uniq (seq-filter #'buffer-live-p buffers))))
    (unless buffers
      (user-error "No sessions to tile"))
    (agent-shell-deck-workspace--check-fits (window-main-window) (length buffers))
    (let ((window (or (car (agent-shell-deck-workspace--main-windows))
                      (user-error "No main window to tile into")))
          (views (mapcar #'agent-shell-deck-compat-view-buffer buffers)))
      (select-window window)
      (delete-other-windows window)
      (set-window-dedicated-p window nil)
      (agent-shell-deck-workspace--grid window views)
      (select-window (get-buffer-window (car views))))))

;;;###autoload
(defun agent-shell-deck-workspace-add (buffer)
  "Show session BUFFER in an extra window of the main area.
The main area is re-tiled with the sessions it already shows, through
their shells or viewports, plus BUFFER.  If the main area already
shows BUFFER, or its viewport, select that window.

Interactively, in a session list, add the session at point; elsewhere,
read one of the sessions the main area does not show."
  (interactive
   (list (if agent-shell-deck-session-at-point-function
             (agent-shell-deck--session-dwim "Add session: ")
           ;; The current shell, the obvious default, is already shown.
           (let ((shown (mapcar (lambda (w) (agent-shell-deck-compat-shell-for-buffer
                                             (window-buffer w)))
                                (agent-shell-deck-workspace--main-windows))))
             (agent-shell-deck-read-session
              "Add session: "
              (lambda (session)
                (not (memq (agent-shell-deck-session-buffer session) shown))))))))
  (let* ((windows (agent-shell-deck-workspace--main-windows))
         (shells (mapcar (lambda (w) (agent-shell-deck-compat-shell-for-buffer
                                      (window-buffer w)))
                         windows)))
    (if-let* ((index (seq-position shells buffer)))
        (select-window (nth index windows))
      (agent-shell-deck-workspace-tile
       (append (seq-uniq (delq nil shells)) (list buffer)))
      (select-window (get-buffer-window (agent-shell-deck-compat-view-buffer buffer))))))

(provide 'agent-shell-deck-workspace)
;;; agent-shell-deck-workspace.el ends here
