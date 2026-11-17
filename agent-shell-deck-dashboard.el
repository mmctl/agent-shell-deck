;;; agent-shell-deck-dashboard.el --- Session dashboard for agent-shell-deck -*- lexical-binding: t; -*-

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

;; A `tabulated-list-mode' view of all agent-shell sessions, grouped
;; into a "Needs attention" section followed by one section per project.
;; The workspace sidebar is the same mode in its compact layout.

;;; Code:

(require 'agent-shell-deck)
(require 'tabulated-list)

(defcustom agent-shell-deck-dashboard-buffer-name "*Agent Deck*"
  "Name of the dashboard buffer."
  :type 'string
  :group 'agent-shell-deck)

(defface agent-shell-deck-heading
  '((t :inherit bold :extend t))
  "Face for group headings in the dashboard."
  :group 'agent-shell-deck)

(defface agent-shell-deck-dimmed
  '((t :inherit shadow))
  "Face for secondary dashboard text."
  :group 'agent-shell-deck)

(defconst agent-shell-deck-dashboard--full-format
  [("State" 10 nil)
   ("Session" 26 t)
   ("Project" 18 t)
   ("Branch" 18 t)
   ("Agent" 12 t)
   ("Model" 16 t)
   ("Since" 11 nil)
   ("Title / detail" 0 nil)]
  "Columns of the full dashboard.")

(defconst agent-shell-deck-dashboard--compact-format
  [("State" 10 nil)
   ("Session" 0 nil)]
  "Columns of the compact layout used by the workspace sidebar.")

(defvar-local agent-shell-deck-dashboard--compact nil
  "Non-nil if this buffer uses the compact layout.
Set by modes derived from `agent-shell-deck-dashboard-mode', such as the
workspace sidebar.")

(defvar-keymap agent-shell-deck-dashboard-mode-map
  :doc "Keymap for `agent-shell-deck-dashboard-mode'."
  :parent tabulated-list-mode-map
  "RET" #'agent-shell-deck-visit
  "o"   #'agent-shell-deck-dashboard-visit-other-window
  "C-o" #'agent-shell-deck-dashboard-display
  "c"   #'agent-shell-deck-new
  "C"   #'agent-shell-deck-resume
  "r"   #'agent-shell-deck-rename
  "R"   #'agent-shell-deck-reload
  "i"   #'agent-shell-deck-interrupt
  "k"   #'agent-shell-deck-kill
  "a"   #'agent-shell-deck-acknowledge
  "A"   #'agent-shell-deck-acknowledge-all
  "j"   #'agent-shell-deck-next
  "W"   #'agent-shell-deck-worktree-new
  "D"   #'agent-shell-deck-worktree-remove
  "v"   #'agent-shell-deck-worktree-status)

(declare-function agent-shell-deck-worktree-new "agent-shell-deck-worktree")
(declare-function agent-shell-deck-worktree-remove "agent-shell-deck-worktree")
(declare-function agent-shell-deck-worktree-status "agent-shell-deck-worktree")

(defun agent-shell-deck-dashboard--id ()
  "Return the shell buffer on the current line, or nil."
  (tabulated-list-get-id))

(define-derived-mode agent-shell-deck-dashboard-mode tabulated-list-mode "Agent-Deck"
  "Major mode listing agent-shell sessions.
Sessions needing attention are listed first, then the others grouped by
project.  The list updates as agents report events.

\\{agent-shell-deck-dashboard-mode-map}"
  :group 'agent-shell-deck
  (setq-local agent-shell-deck-session-at-point-function #'agent-shell-deck-dashboard--id)
  (setq-local tabulated-list-padding 1)
  (setq-local tabulated-list-groups #'agent-shell-deck-dashboard--groups)
  (setq-local revert-buffer-function #'agent-shell-deck-dashboard--revert)
  (setq-local truncate-lines t)
  (agent-shell-deck-dashboard--set-format)
  (add-hook 'agent-shell-deck-update-functions #'agent-shell-deck-dashboard--update)
  (add-hook 'kill-buffer-hook #'agent-shell-deck-dashboard--maybe-unhook nil t))

(defun agent-shell-deck-dashboard--set-format ()
  "Install the column format for the current layout."
  (setq tabulated-list-format (if agent-shell-deck-dashboard--compact
                                  agent-shell-deck-dashboard--compact-format
                                agent-shell-deck-dashboard--full-format))
  (tabulated-list-init-header)
  ;; The compact layout is narrow enough to need no column titles.
  (when agent-shell-deck-dashboard--compact
    (setq header-line-format nil)))

;;;; Entries

(defun agent-shell-deck-dashboard--since (time)
  "Return TIME as a clock time if today, else as a date and time.
Absolute times stay correct between redraws, unlike ages."
  (cond ((null time) "")
        ((equal (format-time-string "%F" time) (format-time-string "%F"))
         (format-time-string "%H:%M" time))
        (t (format-time-string "%m-%d %H:%M" time))))

(defun agent-shell-deck-dashboard--dim (string)
  "Return STRING, or an empty string if nil, with the dimmed face."
  (propertize (or string "") 'face 'agent-shell-deck-dimmed))

(defun agent-shell-deck-dashboard--branch (session)
  "Return the branch column for SESSION, flagging linked worktrees."
  (let ((branch (agent-shell-deck-session-branch session))
        (worktree (agent-shell-deck-location-worktree
                   (agent-shell-deck-session-location session))))
    (cond ((and branch worktree)
           (propertize (concat branch " ⑂")
                       'help-echo (concat "Linked worktree: "
                                          (abbreviate-file-name worktree))))
          (branch branch)
          (t ""))))

(defun agent-shell-deck-dashboard--detail (session)
  "Return the title/detail column for SESSION."
  (let ((detail (agent-shell-deck-session-detail session))
        (title (agent-shell-deck-session-title session)))
    (string-join (delq nil (list (when detail
                                   (propertize detail 'face (agent-shell-deck-dashboard--mark-face session)))
                                 (when title
                                   (car (split-string title "\n")))))
                 "  ")))

(defun agent-shell-deck-dashboard--mark-face (session)
  "Return the face for SESSION's mark."
  (if (eq (agent-shell-deck-session-mark session) 'failed)
      'agent-shell-deck-failed
    'agent-shell-deck-dimmed))

(defun agent-shell-deck-dashboard--entry (session)
  "Return the tabulated-list entry for SESSION."
  (let ((state (agent-shell-deck-state-label (agent-shell-deck-session-state session)))
        (name (agent-shell-deck-session-name session)))
    (list (agent-shell-deck-session-buffer session)
          (if agent-shell-deck-dashboard--compact
              (vector state name)
            (vector state
                    name
                    (or (agent-shell-deck-location-name
                         (agent-shell-deck-session-location session))
                        (agent-shell-deck-dashboard--dim
                         (abbreviate-file-name (agent-shell-deck-session-directory session))))
                    (agent-shell-deck-dashboard--branch session)
                    (or (agent-shell-deck-session-agent session) "")
                    (agent-shell-deck-dashboard--dim (agent-shell-deck-session-model session))
                    (agent-shell-deck-dashboard--dim
                     (agent-shell-deck-dashboard--since (agent-shell-deck-session-changed session)))
                    (agent-shell-deck-dashboard--detail session))))))

(defun agent-shell-deck-dashboard--heading (title count)
  "Return a group heading line for TITLE with COUNT sessions."
  (propertize (format "%s (%d)" title count) 'face 'agent-shell-deck-heading))

(defun agent-shell-deck-dashboard-group (sessions)
  "Group SESSIONS for display; return a list of (TITLE . SESSIONS).
Sessions needing attention form the first group, ordered by urgency.
The others are grouped by project, projects sorted by name, with
sessions outside any project last."
  (let* ((sorted (agent-shell-deck-sort-sessions sessions))
         (attention (seq-filter #'agent-shell-deck-session-attention-p sorted))
         (rest (seq-remove #'agent-shell-deck-session-attention-p sorted))
         (by-project (seq-group-by
                      (lambda (s) (agent-shell-deck-location-root
                                   (agent-shell-deck-session-location s)))
                      rest))
         (projects (sort (mapcar (lambda (group)
                                   (cons (agent-shell-deck-dashboard--project-title (cdr group))
                                         (cdr group)))
                                 (seq-filter #'car by-project))
                         (lambda (a b) (string< (car a) (car b)))))
         (orphans (cdr (assq nil by-project))))
    (append
     (when attention (list (cons "Needs attention" attention)))
     projects
     (when orphans (list (cons "No project" orphans))))))

(defun agent-shell-deck-dashboard--project-title (sessions)
  "Return the heading for the project of SESSIONS."
  (let ((location (agent-shell-deck-session-location (car sessions))))
    (format "%s  %s"
            (agent-shell-deck-location-name location)
            (propertize (abbreviate-file-name (agent-shell-deck-location-root location))
                        'face 'agent-shell-deck-dimmed))))

(defvar-local agent-shell-deck-dashboard--sessions nil
  "Sessions to display at the next print, or nil to fetch them.")

(defun agent-shell-deck-dashboard--groups ()
  "Return the variable `tabulated-list-groups' for the current sessions."
  (let ((sessions (or agent-shell-deck-dashboard--sessions
                      (agent-shell-deck-sessions))))
    (setq agent-shell-deck-dashboard--sessions nil)
    (mapcar (lambda (group)
              (cons (agent-shell-deck-dashboard--heading (car group) (length (cdr group)))
                    (mapcar #'agent-shell-deck-dashboard--entry (cdr group))))
            (agent-shell-deck-dashboard-group sessions))))

;;;; Printing

(defun agent-shell-deck-dashboard--print (&optional sessions)
  "Redraw the current dashboard from SESSIONS, keeping each window's row.
Without SESSIONS, take fresh snapshots.  Every window showing the
dashboard keeps its session (or line, on a heading) at the same screen
line."
  (let ((positions
         (mapcar (lambda (window)
                   (with-selected-window window
                     (list window
                           (or (tabulated-list-get-id) (line-number-at-pos))
                           (count-screen-lines (window-start) (pos-bol)))))
                 (get-buffer-window-list nil nil t)))
        (sessions (or sessions (agent-shell-deck-sessions))))
    (setq agent-shell-deck-dashboard--sessions sessions)
    (tabulated-list-print t)
    (unless sessions
      (let ((inhibit-read-only t))
        (goto-char (point-max))
        (insert (agent-shell-deck-dashboard--dim
                 (substitute-command-keys
                  "No agent-shell sessions.  \\<agent-shell-deck-dashboard-mode-map>\
\\[agent-shell-deck-new] starts one.\n")))))
    (pcase-dolist (`(,window ,row ,offset) positions)
      (when (window-live-p window)
        (when-let* ((pos (agent-shell-deck-dashboard--find row)))
          (with-selected-window window
            (goto-char pos)
            (recenter offset)))))))

(defun agent-shell-deck-dashboard--find (row)
  "Return the position of ROW: a session buffer, or a line number."
  (save-excursion
    (goto-char (point-min))
    (if (integerp row)
        (when (zerop (forward-line (1- row)))
          (point))
      (let (found)
        (while (and (not found) (not (eobp)))
          (if (eq (tabulated-list-get-id) row)
              (setq found (point))
            (forward-line 1)))
        found))))

(defun agent-shell-deck-dashboard--revert (&rest _)
  "Revert the dashboard with fresh state."
  (agent-shell-deck-clear-cache)
  (agent-shell-deck-dashboard--print))

(defun agent-shell-deck-dashboard--update (sessions)
  "Redraw every dashboard buffer from SESSIONS."
  (dolist (buffer (buffer-list))
    (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                   'agent-shell-deck-dashboard-mode)
      (with-current-buffer buffer
        (agent-shell-deck-dashboard--print sessions)))))

(defun agent-shell-deck-dashboard--maybe-unhook ()
  "Remove the update hook when the last dashboard buffer goes away."
  (unless (seq-some (lambda (buffer)
                      (and (not (eq buffer (current-buffer)))
                           (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                                    'agent-shell-deck-dashboard-mode)))
                    (buffer-list))
    (remove-hook 'agent-shell-deck-update-functions #'agent-shell-deck-dashboard--update)))

(defun agent-shell-deck-dashboard-buffer (name)
  "Return the dashboard buffer NAME, creating it if needed."
  (or (get-buffer name)
      (with-current-buffer (get-buffer-create name)
        (agent-shell-deck-dashboard-mode)
        (agent-shell-deck-dashboard--print)
        (current-buffer))))

;;;; Commands

;;;###autoload
(defun agent-shell-deck ()
  "Show the agent-shell session dashboard.
Enables `agent-shell-deck-mode' so the dashboard stays current."
  (interactive)
  (agent-shell-deck--ensure-mode)
  (let* ((name agent-shell-deck-dashboard-buffer-name)
         (existing (get-buffer name))
         (buffer (agent-shell-deck-dashboard-buffer name)))
    (when existing
      (with-current-buffer buffer
        (agent-shell-deck-dashboard--print)))
    (pop-to-buffer-same-window buffer)))

(defun agent-shell-deck-dashboard--require-id ()
  "Return the shell buffer on this line or signal a user error."
  (or (agent-shell-deck--session-at-point)
      (user-error "No session on this line")))

(defun agent-shell-deck-dashboard-visit-other-window ()
  "Show the session on this line in another window and select it."
  (interactive nil agent-shell-deck-dashboard-mode)
  (switch-to-buffer-other-window (agent-shell-deck-dashboard--require-id)))

(defun agent-shell-deck-dashboard-display ()
  "Show the session on this line in another window, keeping point here."
  (interactive nil agent-shell-deck-dashboard-mode)
  (agent-shell-deck--display-other-window (agent-shell-deck-dashboard--require-id)))

(provide 'agent-shell-deck-dashboard)
;;; agent-shell-deck-dashboard.el ends here
