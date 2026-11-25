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

;; An optional tab dedicated to agents: a compact session list in a side
;; window and agent shells in the main area, one at a time or tiled.
;;
;; While the workspace tab is current, sessions opened through
;; agent-shell-deck (from the sidebar, the dashboard, or
;; `agent-shell-deck-next') are shown in the main area.  Nothing else
;; about window management changes: other buffers display as usual,
;; and other tabs are unaffected.

;;; Code:

(require 'agent-shell-deck)
(require 'agent-shell-deck-dashboard)
(require 'tab-bar)

(defcustom agent-shell-deck-workspace-tab-name "Agents"
  "Name of the workspace tab.
The workspace is recognized by this name, so renaming the tab detaches
it."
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
  "Name of the sidebar buffer.")

;;;; Tab

(defun agent-shell-deck-workspace--tab-p (tab)
  "Return non-nil if TAB is a workspace tab.
Only an explicitly named tab counts, so an automatically named tab whose
buffer happens to share the name is not mistaken for the workspace."
  (and (alist-get 'explicit-name tab)
       (equal (alist-get 'name tab) agent-shell-deck-workspace-tab-name)))

(defun agent-shell-deck-workspace--tab (&optional frame)
  "Return the workspace tab of FRAME, or nil."
  (seq-find #'agent-shell-deck-workspace--tab-p (funcall tab-bar-tabs-function frame)))

(defun agent-shell-deck-workspace-active-p (&optional frame)
  "Return non-nil if the current tab of FRAME is the workspace."
  (agent-shell-deck-workspace--tab-p
   (assq 'current-tab (funcall tab-bar-tabs-function frame))))

(defun agent-shell-deck-workspace--count-tabs ()
  "Return the number of workspace tabs across all frames."
  (seq-reduce (lambda (count frame)
                (+ count (seq-count #'agent-shell-deck-workspace--tab-p
                                    (funcall tab-bar-tabs-function frame))))
              (frame-list) 0))

(defun agent-shell-deck-workspace--release-sidebar ()
  "Kill the sidebar buffer and stop watching tab closes."
  (remove-hook 'tab-bar-tab-pre-close-functions
               #'agent-shell-deck-workspace--before-tab-close)
  (when-let* ((sidebar (get-buffer agent-shell-deck-workspace--sidebar-name)))
    (kill-buffer sidebar)))

(defun agent-shell-deck-workspace--before-tab-close (tab only)
  "Release the sidebar if TAB is the last workspace tab being closed.
ONLY is non-nil when TAB is the frame's only tab, which is not closed."
  (when (and (not only)
             (agent-shell-deck-workspace--tab-p tab)
             (<= (agent-shell-deck-workspace--count-tabs) 1))
    (agent-shell-deck-workspace--release-sidebar)))

;;;; Windows

(defun agent-shell-deck-workspace--main-windows (&optional frame)
  "Return the live non-side windows of FRAME in cyclic order."
  (seq-remove (lambda (w) (window-parameter w 'window-side))
              (window-list frame 'no-minibuf (frame-first-window frame))))

(defun agent-shell-deck-workspace--sidebar-window (&optional frame)
  "Return the window showing the sidebar in FRAME, or nil."
  (when-let* ((buffer (get-buffer agent-shell-deck-workspace--sidebar-name)))
    (get-buffer-window buffer frame)))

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

(defun agent-shell-deck-workspace-display-in-main (buffer alist)
  "Display BUFFER in the workspace main area; a `display-buffer' action.
Does nothing unless the workspace tab is current, so a display deferred
past a tab switch follows the user's usual rules.  When no main-area
window may be used (all dedicated, or only the selected one while
`inhibit-same-window' is requested), split one to the right.  ALIST is
the action alist."
  (when (agent-shell-deck-workspace-active-p)
    (if-let* ((window (agent-shell-deck-workspace--pick-window buffer alist)))
        (display-buffer-use-some-window
         buffer (cons (cons 'some-window (lambda (&rest _) window)) alist))
      (when-let* ((target (car (agent-shell-deck-workspace--main-windows))))
        (display-buffer-in-direction
         buffer (append `((direction . right) (window . ,target)) alist))))))

(defun agent-shell-deck-workspace--display-action ()
  "Return the main-area display action while the workspace is current."
  (when (agent-shell-deck-workspace-active-p)
    '((display-buffer-reuse-window agent-shell-deck-workspace-display-in-main)
      (reusable-frames . nil))))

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
  "Compact session list shown in the agent workspace.
\\{agent-shell-deck-workspace-sidebar-mode-map}"
  :group 'agent-shell-deck
  (setq agent-shell-deck-dashboard--compact t))

(defun agent-shell-deck-workspace--sidebar-buffer ()
  "Return the sidebar buffer, creating it if needed."
  (or (get-buffer agent-shell-deck-workspace--sidebar-name)
      (with-current-buffer (get-buffer-create agent-shell-deck-workspace--sidebar-name)
        (agent-shell-deck-workspace-sidebar-mode)
        (agent-shell-deck-dashboard--print)
        (current-buffer))))

(defun agent-shell-deck-workspace-show-sidebar ()
  "Show the sidebar in the selected frame and return its window."
  ;; Also re-armed here: the hook is dropped with the last workspace tab,
  ;; and a tab can come back (`tab-bar-undo-close-tab') without passing
  ;; through workspace creation.
  (add-hook 'tab-bar-tab-pre-close-functions
            #'agent-shell-deck-workspace--before-tab-close)
  (or (agent-shell-deck-workspace--sidebar-window)
      (when-let* ((window (display-buffer-in-side-window
                           (agent-shell-deck-workspace--sidebar-buffer)
                           `((side . ,agent-shell-deck-workspace-sidebar-side)
                             (slot . 0)
                             (window-width . ,agent-shell-deck-workspace-sidebar-width)
                             (dedicated . t)
                             (preserve-size . (t . nil))
                             (window-parameters . ((no-delete-other-windows . t)))))))
        ;; Fit the list to the new window right away, not at redisplay.
        (with-current-buffer (window-buffer window)
          (agent-shell-deck-dashboard--print))
        window)))

(defun agent-shell-deck-workspace--initial-buffer ()
  "Return the buffer to show in the main area of a new workspace.
The most urgent session needing attention, else the most recently used
session, else the full dashboard."
  (let ((sessions (agent-shell-deck-sessions)))
    (or (when-let* ((urgent (car (agent-shell-deck-sort-sessions
                                  (seq-filter #'agent-shell-deck-session-attention-p
                                              sessions)))))
          (agent-shell-deck-session-buffer urgent))
        (when sessions (agent-shell-deck-session-buffer (car sessions)))
        (agent-shell-deck-dashboard-buffer agent-shell-deck-dashboard-buffer-name))))

;;;; Commands

;;;###autoload
(defun agent-shell-deck-workspace ()
  "Switch to the agent workspace tab, or back from it.
Creates the tab on first use, with the session sidebar and the most
urgent session.  When the workspace is current, switch to the most
recently used other tab."
  (interactive)
  (agent-shell-deck--ensure-mode)
  (cond
   ((agent-shell-deck-workspace-active-p)
    (tab-bar-switch-to-recent-tab))
   ((agent-shell-deck-workspace--tab)
    (tab-bar-switch-to-tab agent-shell-deck-workspace-tab-name)
    (agent-shell-deck-workspace-show-sidebar))
   (t
    (let ((buffer (agent-shell-deck-workspace--initial-buffer)))
      (tab-bar-new-tab)
      ;; The new tab may start from a side window (a compilation popup,
      ;; say), which cannot become the only window.
      (select-window (or (car (agent-shell-deck-workspace--main-windows))
                         (user-error "No main window in this frame")))
      (delete-other-windows)
      ;; Not `switch-to-buffer': with `switch-to-buffer-obey-display-actions'
      ;; the user's rules could send the shell to another window.
      (set-window-buffer (selected-window) buffer)
      (set-window-dedicated-p (selected-window) nil)
      (agent-shell-deck-workspace-show-sidebar)
      (tab-bar-rename-tab agent-shell-deck-workspace-tab-name)))))

(defun agent-shell-deck-workspace-close ()
  "Close the workspace tab of the selected frame.
Agent sessions keep running.  The sidebar buffer is killed with the
last workspace tab, however that tab is closed."
  (interactive)
  (let ((tab (or (agent-shell-deck-workspace--tab)
                 (user-error "No agent workspace in this frame"))))
    (tab-bar-close-tab (1+ (seq-position (funcall tab-bar-tabs-function) tab)))))

(defun agent-shell-deck-workspace-toggle-sidebar ()
  "Show or hide the sidebar in the workspace."
  (interactive)
  (if-let* ((window (agent-shell-deck-workspace--sidebar-window)))
      (delete-window window)
    (agent-shell-deck-workspace-show-sidebar)))

(defun agent-shell-deck-workspace-peek ()
  "Show sessions in the main area, keeping the selected window selected.
In a session list, show the marked sessions, else the project of a
heading line, else the session at point; several sessions are tiled."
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

(defun agent-shell-deck-workspace-tile (buffers)
  "Show BUFFERS side by side in the main area of the selected frame.
Interactively, with a numeric prefix argument N, tile the N most urgent
sessions; in a session list, the marked sessions, else the project of a
heading line, else the session at point; elsewhere, read them.

The main area is replaced; the sidebar, and other side windows with the
`no-delete-other-windows' parameter, are kept."
  (interactive
   (list (let ((sessions (agent-shell-deck-sort-sessions (agent-shell-deck-sessions))))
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
                      (user-error "No main window to tile into"))))
      (select-window window)
      (delete-other-windows window)
      (set-window-dedicated-p window nil)
      (agent-shell-deck-workspace--grid window buffers)
      (select-window (get-buffer-window (car buffers))))))

(defun agent-shell-deck-workspace-add (buffer)
  "Show session BUFFER in an extra window of the main area.
The main area is re-tiled with the sessions it already shows plus
BUFFER."
  (interactive (list (agent-shell-deck--session-dwim "Add session: ")))
  (let* ((shown (seq-uniq
                 (seq-filter #'agent-shell-deck-compat-shell-p
                             (mapcar #'window-buffer (agent-shell-deck-workspace--main-windows)))))
         (buffers (append (delq buffer shown) (list buffer))))
    (agent-shell-deck-workspace-tile buffers)
    (select-window (get-buffer-window buffer))))

(provide 'agent-shell-deck-workspace)
;;; agent-shell-deck-workspace.el ends here
