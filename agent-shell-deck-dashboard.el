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

;; A `tabulated-list-mode' view of all agent-shell sessions, one group
;; per project, most urgent sessions first within each.  Columns are
;; fitted to the window; narrow windows get a compact layout, which the
;; workspace sidebar always uses.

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

(defconst agent-shell-deck-dashboard--columns
  '((state  "State"   10)
    (label  "Session" 20)
    (title  "Title"   nil)
    (branch "Branch"  20)
    (agent  "Agent"   12)
    (model  "Model"   18)
    (since  "Since"   11))
  "Columns of the full layout, in order, as (KEY NAME MAXIMUM-WIDTH).
The state column always has its maximum width and the title takes the
room left.  The others are as wide as their widest cell, at most
MAXIMUM-WIDTH and at least as wide as NAME; empty ones are left out.")

(defconst agent-shell-deck-dashboard--droppable '(agent model since branch)
  "Full-layout columns given up, in this order, to make room for the title.")

(defconst agent-shell-deck-dashboard--min-title-width 32
  "Narrowest title column of the full layout.
Narrower windows get the compact layout.")

(defvar-local agent-shell-deck-dashboard--compact nil
  "Non-nil if this buffer always uses the compact layout.
Set by modes derived from `agent-shell-deck-dashboard-mode', such as the
workspace sidebar.  Other dashboards use it in narrow windows.")

(defvar-local agent-shell-deck-dashboard--layout nil
  "Columns of the current layout, as (KEY NAME WIDTH).")

(defvar-local agent-shell-deck-dashboard--width nil
  "Window width the current layout was made for, or nil.")

(defvar-local agent-shell-deck-dashboard--root nil
  "Project root this list is limited to, or nil to list every session.")

(defvar agent-shell-deck-dashboard-heading-marker-function nil
  "Function returning a marker for a project heading, or nil.
Called with the project root, or nil for sessions outside any project;
a non-nil string is shown after the heading's counts.")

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
  "v"   #'agent-shell-deck-worktree-status
  "s"   #'agent-shell-deck-send
  "S"   #'agent-shell-deck-dashboard-sort
  "w"   #'agent-shell-deck-workspace-project
  "m"   #'agent-shell-deck-dashboard-mark
  "u"   #'agent-shell-deck-dashboard-unmark
  "U"   #'agent-shell-deck-dashboard-unmark-all
  "TAB" #'agent-shell-deck-dashboard-toggle-fold
  "<backtab>" #'agent-shell-deck-dashboard-toggle-fold-all
  "M-n" #'agent-shell-deck-dashboard-next-project
  "M-p" #'agent-shell-deck-dashboard-previous-project
  ;; Column widths follow the window and are recomputed on every redraw.
  "{"   #'undefined
  "}"   #'undefined)

(declare-function agent-shell-deck-worktree-new "agent-shell-deck-worktree")
(declare-function agent-shell-deck-worktree-remove "agent-shell-deck-worktree")
(declare-function agent-shell-deck-worktree-status "agent-shell-deck-worktree")
(declare-function agent-shell-deck-workspace-project "agent-shell-deck-workspace")

(defun agent-shell-deck-dashboard--id ()
  "Return the shell buffer on the current line, or nil."
  (tabulated-list-get-id))

(define-derived-mode agent-shell-deck-dashboard-mode tabulated-list-mode "Agent-Deck"
  "Major mode listing agent-shell sessions, grouped by project.
Within a project, sessions needing attention come first.  Commands
that can act on several sessions act on the marked ones, else on the
project of a heading line, else on the session at point.  The list
updates as agents report events, and its columns follow the width of
the window: narrow windows get a compact layout with one-character
state glyphs.

\\{agent-shell-deck-dashboard-mode-map}"
  :group 'agent-shell-deck
  (setq-local agent-shell-deck-session-at-point-function #'agent-shell-deck-dashboard--id)
  (setq-local agent-shell-deck-targets-function #'agent-shell-deck-dashboard--targets)
  (setq-local agent-shell-deck-project-at-point-function
              (lambda () (car (agent-shell-deck-dashboard--heading-group))))
  (setq-local mode-line-process '(:eval (agent-shell-deck-dashboard--mode-line)))
  (setq-local tabulated-list-padding 1)
  (setq-local tabulated-list-groups #'agent-shell-deck-dashboard--groups)
  (setq-local tabulated-list-printer #'agent-shell-deck-dashboard--print-entry)
  (setq-local revert-buffer-function #'agent-shell-deck-dashboard--revert)
  (setq-local truncate-lines t)
  (add-hook 'window-size-change-functions #'agent-shell-deck-dashboard--refit nil t)
  (add-hook 'window-buffer-change-functions #'agent-shell-deck-dashboard--refit nil t)
  (add-hook 'agent-shell-deck-update-functions #'agent-shell-deck-dashboard--update)
  (add-hook 'kill-buffer-hook #'agent-shell-deck-dashboard--maybe-unhook nil t))

;;;; Cells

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
           ;; In front, so truncating a long branch name keeps it.
           (propertize (concat "⑂ " branch)
                       'help-echo (concat "Linked worktree: "
                                          (abbreviate-file-name worktree))))
          (branch branch)
          (t ""))))

(defun agent-shell-deck-dashboard--label (session)
  "Return the short name of SESSION.
agent-shell's buffer names, \"<Agent> @ <project>: <title>\" by default,
\"<Agent> Agent @ <project>\" and its kebab-case variant otherwise,
repeat the project of the group heading and the title column, so only
the agent name and any <N> suffix are kept.  A name whose project
differs from the heading's, as agent-shell may name it after projectile
or a linked worktree, loses only its title.  Other names, such as ones
given with `agent-shell-deck-rename', are kept whole."
  (let ((name (agent-shell-deck-session-name session))
        (project (agent-shell-deck-location-name (agent-shell-deck-session-location session))))
    (propertize
     (cond
      ((and project
            (string-match (concat "\\`\\(.+?\\)\\(?: Agent\\|-agent\\)? @ "
                                  (regexp-quote project) "\\(?:: .*?\\)?\\(<[0-9]+>\\)?\\'")
                          name))
       (concat (match-string 1 name) (match-string 2 name)))
      ((string-match "\\`\\(.+? @ [^:]+?\\): .*?\\(<[0-9]+>\\)?\\'" name)
       (concat (match-string 1 name) (match-string 2 name)))
      (t name))
     'help-echo (format "%s\n%s" name (abbreviate-file-name
                                       (agent-shell-deck-session-directory session))))))

(defun agent-shell-deck-dashboard--title (session)
  "Return the title cell of SESSION: the reason for its mark, then its title.
A session outside any project and without a title shows its directory
instead, which no heading names."
  (let ((detail (agent-shell-deck--first-line (agent-shell-deck-session-detail session)))
        (title (agent-shell-deck--first-line (agent-shell-deck-session-title session))))
    (string-join
     (delq nil (list (when detail
                       (propertize detail 'face (agent-shell-deck-dashboard--mark-face session)))
                     (cond (title)
                           ((not (agent-shell-deck-location-root
                                  (agent-shell-deck-session-location session)))
                            (agent-shell-deck-dashboard--dim
                             (abbreviate-file-name (agent-shell-deck-session-directory session)))))))
     "  ")))

(defun agent-shell-deck-dashboard--mark-face (session)
  "Return the face for SESSION's mark."
  (if (eq (agent-shell-deck-session-mark session) 'failed)
      'agent-shell-deck-failed
    'agent-shell-deck-dimmed))

(defun agent-shell-deck-dashboard--cell (key session)
  "Return the cell of column KEY for SESSION."
  (pcase-exhaustive key
    ('glyph (agent-shell-deck-state-glyph (agent-shell-deck-session-state session)))
    ('state (agent-shell-deck-state-label (agent-shell-deck-session-state session)))
    ('label (agent-shell-deck-dashboard--label session))
    ('title (agent-shell-deck-dashboard--title session))
    ('branch (agent-shell-deck-dashboard--branch session))
    ('agent (or (agent-shell-deck-session-agent session) ""))
    ('model (agent-shell-deck-dashboard--dim (agent-shell-deck-session-model session)))
    ('since (agent-shell-deck-dashboard--dim
             (agent-shell-deck-dashboard--since (agent-shell-deck-session-changed session))))))

(defun agent-shell-deck-dashboard--fit (string width)
  "Return STRING cut to WIDTH columns, ending in an ellipsis if cut."
  (if (> width 0)
      (truncate-string-to-width string width nil nil t)
    ""))

(defun agent-shell-deck-dashboard--entry (session)
  "Return the tabulated-list entry for SESSION in the current layout.
Cells are cut to their column width here, because `tabulated-list'
leaves the last column alone, and which column is last depends on the
window width."
  (list (agent-shell-deck-session-buffer session)
        (vconcat
         (mapcar (pcase-lambda (`(,key ,_name ,width))
                   (agent-shell-deck-dashboard--fit
                    (agent-shell-deck-dashboard--cell key session) width))
                 agent-shell-deck-dashboard--layout))))

;;;; Layout

(defun agent-shell-deck-dashboard--column-width (key name maximum sessions)
  "Return the width of column KEY titled NAME for SESSIONS.
That is the width of the widest cell, at most MAXIMUM and at least the
width of NAME, or 0 if every cell is empty."
  (let ((widest (seq-reduce (lambda (width session)
                              (max width (string-width
                                          (agent-shell-deck-dashboard--cell key session))))
                            sessions 0)))
    (if (zerop widest)
        0
      (min maximum (max widest (string-width name))))))

(defun agent-shell-deck-dashboard--title-room (columns width)
  "Return the room the other COLUMNS leave the title in a line WIDTH wide."
  (- width tabulated-list-padding
     (seq-reduce (lambda (sum column)
                   (if (eq (car column) 'title) sum (+ sum (nth 2 column) 1)))
                 columns 0)))

(defun agent-shell-deck-dashboard--full-layout (sessions width)
  "Return the full layout for SESSIONS in WIDTH columns, or nil if too narrow.
Columns in `agent-shell-deck-dashboard--droppable' are given up in order
until the title has `agent-shell-deck-dashboard--min-title-width'
columns."
  (let ((columns
         (seq-keep (pcase-lambda (`(,key ,name ,maximum))
                     (let ((width (pcase key
                                    ('state maximum)
                                    ('title 0)
                                    ('label (max (string-width name)
                                                 (agent-shell-deck-dashboard--column-width
                                                  key name maximum sessions)))
                                    (_ (agent-shell-deck-dashboard--column-width
                                        key name maximum sessions)))))
                       (when (or (> width 0) (memq key '(label title)))
                         (list key name width))))
                   agent-shell-deck-dashboard--columns))
        (droppable agent-shell-deck-dashboard--droppable))
    (while (and droppable
                (< (agent-shell-deck-dashboard--title-room columns width)
                   agent-shell-deck-dashboard--min-title-width))
      (setq columns (assq-delete-all (pop droppable) columns)))
    (let ((room (agent-shell-deck-dashboard--title-room columns width)))
      (when (>= room agent-shell-deck-dashboard--min-title-width)
        (setf (nth 2 (assq 'title columns)) room)
        columns))))

(defun agent-shell-deck-dashboard--compact-layout (sessions width)
  "Return the compact layout for SESSIONS in WIDTH columns.
A state glyph, the short name in at most a third of WIDTH (but 8
columns when there is room), and the title."
  (let* ((label-room (min (max 8 (/ width 3))
                          ;; Padding, glyph and two column gaps.
                          (max 0 (- width tabulated-list-padding 3))))
         (columns (list (list 'glyph "State" 1)
                        (list 'label "Session" (agent-shell-deck-dashboard--column-width
                                                'label "" label-room sessions))
                        (list 'title "Title" 0))))
    (setf (nth 2 (assq 'title columns))
          (max 0 (agent-shell-deck-dashboard--title-room columns width)))
    columns))

(defun agent-shell-deck-dashboard--layout (sessions width)
  "Return the columns showing SESSIONS in WIDTH columns, as (KEY NAME WIDTH)."
  (or (unless agent-shell-deck-dashboard--compact
        (agent-shell-deck-dashboard--full-layout sessions width))
      (agent-shell-deck-dashboard--compact-layout sessions width)))

(defun agent-shell-deck-dashboard--compact-p ()
  "Return non-nil if the current layout is the compact one."
  (assq 'glyph agent-shell-deck-dashboard--layout))

(defun agent-shell-deck-dashboard--set-layout (layout)
  "Install LAYOUT, a list of (KEY NAME WIDTH), as the column format."
  (setq agent-shell-deck-dashboard--layout layout
        tabulated-list-format
        (vconcat (mapcar (pcase-lambda (`(,key ,name ,width))
                           (list name width (and (memq key '(label branch agent model)) t)))
                         layout)))
  (tabulated-list-init-header)
  ;; Compact rows need no column titles.
  (when (agent-shell-deck-dashboard--compact-p)
    (setq header-line-format nil)))

(defun agent-shell-deck-dashboard--window-width ()
  "Return the width to lay out the current buffer for.
That is the narrowest window showing it, so every window fits the
lines; without one, the width of the last layout, else of the selected
window."
  (if-let* ((windows (get-buffer-window-list nil nil t)))
      (apply #'min (mapcar #'window-max-chars-per-line windows))
    (or agent-shell-deck-dashboard--width (window-max-chars-per-line))))

(defvar-local agent-shell-deck-dashboard--stale nil
  "Non-nil if an update came while no window showed this dashboard.")

(defun agent-shell-deck-dashboard--refit (window)
  "Redraw the dashboard in WINDOW if stale or the width it has to fit changed.
Runs from window change hooks.  Width changes no hook reports, such as
from line numbers or text scaling, are picked up at the next redraw."
  ;; Since Emacs 31, the hook also runs for the window a dashboard was
  ;; just removed from, which shows another buffer by then.
  (let ((buffer (window-buffer window)))
    (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                   'agent-shell-deck-dashboard-mode)
      (with-current-buffer buffer
        (when (or agent-shell-deck-dashboard--stale
                  (not (eql (agent-shell-deck-dashboard--window-width)
                            agent-shell-deck-dashboard--width)))
          (agent-shell-deck-dashboard--print))))))

;;;; Groups

(defun agent-shell-deck-dashboard--project-name (sessions)
  "Return the name of the project of SESSIONS."
  (agent-shell-deck-location-name (agent-shell-deck-session-location (car sessions))))

(defun agent-shell-deck-dashboard-group (sessions)
  "Group SESSIONS by project; return a list of (ROOT . SESSIONS).
ROOT is the project root, or nil for the sessions outside any project,
which come last.  Projects are sorted by name, so they keep their place
whatever their sessions do.  Within a project, sessions are sorted with
`agent-shell-deck-sort-sessions', most urgent first."
  (let* ((groups (seq-group-by (lambda (s) (agent-shell-deck-location-root
                                            (agent-shell-deck-session-location s)))
                               sessions))
         (projects (sort (seq-filter #'car groups)
                         :key (lambda (group)
                                (list (downcase (or (agent-shell-deck-dashboard--project-name
                                                     (cdr group))
                                                    ""))
                                      (car group))))))
    (mapcar (lambda (group)
              (cons (car group) (agent-shell-deck-sort-sessions (cdr group))))
            (append projects (when-let* ((orphans (assq nil groups)))
                               (list orphans))))))

(defun agent-shell-deck-dashboard--group-titles (groups)
  "Return the heading titles of GROUPS, from `agent-shell-deck-dashboard-group'.
A project is named after its directory, or by its root when another
project has the same name."
  (let ((names (mapcar (lambda (group)
                         (and (car group) (agent-shell-deck-dashboard--project-name (cdr group))))
                       groups)))
    (cl-mapcar (lambda (group name)
                 (cond ((null (car group)) "No project")
                       ((> (seq-count (lambda (other) (equal other name)) names) 1)
                        (abbreviate-file-name (car group)))
                       (t name)))
               groups names)))

(defun agent-shell-deck-dashboard--heading (title root sessions width &optional folded)
  "Return the heading of the group TITLE of SESSIONS, at most WIDTH wide.
The title is shortened to keep the session and attention counts in
view.  ROOT, the project root or nil, is shown as help.  FOLDED adds
an ellipsis, as Magit shows folded sections."
  (let* ((waiting (seq-count #'agent-shell-deck-session-attention-p sessions))
         (attention (cond ((zerop waiting) "")
                          ((agent-shell-deck-dashboard--compact-p) (format ", %d!" waiting))
                          (t (format ", %d %s you" waiting (if (= waiting 1) "needs" "need")))))
         (counts (concat (format " (%d" (length sessions))
                         (propertize attention 'face 'agent-shell-deck-mode-line)
                         ")"
                         (if folded "…" "")
                         (when-let* ((marker (and agent-shell-deck-dashboard-heading-marker-function
                                                  (funcall agent-shell-deck-dashboard-heading-marker-function
                                                           root))))
                           (concat " " marker))))
         (heading (agent-shell-deck-dashboard--fit
                   (concat (agent-shell-deck-dashboard--fit
                            title (- width (string-width counts)))
                           counts)
                   width)))
    (add-face-text-property 0 (length heading) 'agent-shell-deck-heading t heading)
    (if root
        (propertize heading 'help-echo (abbreviate-file-name root))
      heading)))

(defvar-local agent-shell-deck-dashboard--sessions nil
  "Sessions to display at the next print, or nil to fetch them.")

(defvar-local agent-shell-deck-dashboard--marked nil
  "Marked shell buffers of this dashboard.")

(defvar-local agent-shell-deck-dashboard--folded nil
  "Project roots of the folded groups of this dashboard; nil for no project.")

(defun agent-shell-deck-dashboard--groups ()
  "Return the variable `tabulated-list-groups' for the current sessions."
  (let* ((sessions (or agent-shell-deck-dashboard--sessions
                       (agent-shell-deck-dashboard--listed (agent-shell-deck-sessions))))
         (groups (agent-shell-deck-dashboard-group sessions))
         (width (or agent-shell-deck-dashboard--width (window-max-chars-per-line))))
    (setq agent-shell-deck-dashboard--sessions nil)
    (cl-mapcar (lambda (group title)
                 (let ((folded (member (car group) agent-shell-deck-dashboard--folded)))
                   (cons (propertize
                          (agent-shell-deck-dashboard--heading
                           title (car group) (cdr group) width folded)
                          'agent-shell-deck-group (list (car group)))
                         (unless folded
                           (mapcar #'agent-shell-deck-dashboard--entry (cdr group))))))
               groups (agent-shell-deck-dashboard--group-titles groups))))

;;;; Printing

(defun agent-shell-deck-dashboard--listed (sessions)
  "Return the SESSIONS this list shows: those of its project, if limited."
  (if agent-shell-deck-dashboard--root
      (seq-filter (lambda (s) (equal (agent-shell-deck-location-root
                                      (agent-shell-deck-session-location s))
                                     agent-shell-deck-dashboard--root))
                  sessions)
    sessions))

(defun agent-shell-deck-dashboard--print (&optional sessions)
  "Redraw the current dashboard from SESSIONS, keeping each window's row.
Without SESSIONS, take fresh snapshots.  The layout is recomputed for
the width of the windows showing the dashboard, and every such window
keeps its session (or line, on a heading) at the same screen line."
  (let ((positions
         (mapcar (lambda (window)
                   (with-selected-window window
                     (list window
                           (or (tabulated-list-get-id)
                               ;; A heading stands for its project: keep
                               ;; it, not its line number, under point.
                               (when-let* ((group (agent-shell-deck-dashboard--heading-group)))
                                 (cons 'group group))
                               (line-number-at-pos))
                           (count-screen-lines (window-start) (pos-bol))
                           (line-number-at-pos))))
                 (get-buffer-window-list nil nil t)))
        (sessions (agent-shell-deck-dashboard--listed
                   (or sessions (agent-shell-deck-sessions))))
        (width (agent-shell-deck-dashboard--window-width)))
    (agent-shell-deck-dashboard--prune sessions)
    (setq agent-shell-deck-dashboard--stale nil
          agent-shell-deck-dashboard--width width
          agent-shell-deck-dashboard--sessions sessions)
    (agent-shell-deck-dashboard--set-layout
     (agent-shell-deck-dashboard--layout sessions width))
    ;; Printing fails on a sort column the layout left out; ignore the
    ;; sort until a wider window brings the column back.
    (let ((tabulated-list-sort-key
           (and (assoc (car tabulated-list-sort-key) (append tabulated-list-format nil))
                tabulated-list-sort-key)))
      (tabulated-list-print t))
    (unless sessions
      (let ((inhibit-read-only t))
        (goto-char (point-max))
        (insert (agent-shell-deck-dashboard--dim
                 (substitute-command-keys
                  "No agent-shell sessions.  \\<agent-shell-deck-dashboard-mode-map>\
\\[agent-shell-deck-new] starts one.\n")))))
    (pcase-dolist (`(,window ,row ,offset ,line) positions)
      (when (window-live-p window)
        (with-selected-window window
          ;; A row that is gone (its session killed or restarted) leaves
          ;; point on the same line, or the last one.
          (goto-char (or (agent-shell-deck-dashboard--find row)
                         (progn (goto-char (point-min))
                                (forward-line (1- line))
                                (point))))
          (recenter offset))))))

(defun agent-shell-deck-dashboard--find (row)
  "Return the position of ROW.
ROW is a session buffer, (group ROOT) for a project heading, or a line
number."
  (save-excursion
    (goto-char (point-min))
    (if (integerp row)
        (when (zerop (forward-line (1- row)))
          (point))
      (let ((matches (if (eq (car-safe row) 'group)
                         (lambda () (equal (agent-shell-deck-dashboard--heading-group) (cdr row)))
                       (lambda () (eq (tabulated-list-get-id) row))))
            found)
        (while (and (not found) (not (eobp)))
          (if (funcall matches)
              (setq found (point))
            (forward-line 1)))
        found))))

(defun agent-shell-deck-dashboard--revert (&rest _)
  "Revert the dashboard with fresh state."
  (agent-shell-deck-clear-cache)
  (agent-shell-deck-dashboard--print))

(defun agent-shell-deck-dashboard--update (sessions)
  "Redraw every dashboard buffer shown in a window from SESSIONS.
The others are marked stale and redrawn once shown: redrawing erases
the buffer, which would move the point that windows keep for it while
showing something else (in other tabs, or to return to) to the top."
  (dolist (buffer (buffer-list))
    (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                   'agent-shell-deck-dashboard-mode)
      (with-current-buffer buffer
        (if (get-buffer-window buffer t)
            (agent-shell-deck-dashboard--print sessions)
          (setq agent-shell-deck-dashboard--stale t))))))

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

;;;; Marks and folding

(defun agent-shell-deck-dashboard--prune (sessions)
  "Forget marks and folds of sessions and projects not among SESSIONS."
  (let ((buffers (mapcar #'agent-shell-deck-session-buffer sessions))
        (roots (mapcar (lambda (s) (agent-shell-deck-location-root
                                    (agent-shell-deck-session-location s)))
                       sessions)))
    (setq agent-shell-deck-dashboard--marked
          (seq-filter (lambda (b) (memq b buffers)) agent-shell-deck-dashboard--marked)
          agent-shell-deck-dashboard--folded
          (seq-filter (lambda (r) (member r roots)) agent-shell-deck-dashboard--folded))))

(defun agent-shell-deck-dashboard--print-entry (id cols)
  "Print the entry ID with COLS, tagged if marked.
The `tabulated-list-printer' of the dashboard, so that every print,
including sorting, shows the marks."
  (tabulated-list-print-entry id cols)
  (when (memq id agent-shell-deck-dashboard--marked)
    (save-excursion
      (forward-line -1)
      (tabulated-list-put-tag ">"))))

(defun agent-shell-deck-dashboard--mode-line ()
  "Return the mode-line count of marked sessions, which folds may hide."
  (when-let* ((marked (seq-filter #'buffer-live-p agent-shell-deck-dashboard--marked)))
    (format " %d marked" (length marked))))

(defun agent-shell-deck-dashboard--heading-group (&optional pos)
  "Return the group of the heading at POS as (ROOT), or nil if no heading."
  (get-text-property (or pos (pos-bol)) 'agent-shell-deck-group))

(defun agent-shell-deck-dashboard--group-at-point ()
  "Return the group of the line at point as (ROOT): its own or the one above."
  (save-excursion
    (forward-line 0)
    (let (group)
      (while (and (not (setq group (agent-shell-deck-dashboard--heading-group)))
                  (zerop (forward-line -1))))
      group)))

(defun agent-shell-deck-dashboard--group-buffers (root)
  "Return the shell buffers of the sessions of the project at ROOT.
ROOT nil stands for sessions outside any project.  Buffers are in
display order."
  (mapcar #'agent-shell-deck-session-buffer
          (cdr (assoc root (agent-shell-deck-dashboard-group
                            (agent-shell-deck-dashboard--listed (agent-shell-deck-sessions)))))))

(defun agent-shell-deck-dashboard--targets ()
  "Return the sessions commands act on: marked, else heading's, else at point."
  (cond
   ((seq-filter #'buffer-live-p agent-shell-deck-dashboard--marked))
   ((agent-shell-deck-dashboard--heading-group)
    (agent-shell-deck-dashboard--group-buffers
     (car (agent-shell-deck-dashboard--heading-group))))
   ((agent-shell-deck--session-at-point)
    (list (agent-shell-deck--session-at-point)))))

(defun agent-shell-deck-dashboard--goto-group (root)
  "Move to the heading of the group of ROOT, if shown."
  (when-let* ((pos (agent-shell-deck-dashboard--find (list 'group root))))
    (goto-char pos)))

(defun agent-shell-deck-dashboard--set-marks (mark)
  "Mark (MARK non-nil) or unmark the sessions at point, then move on.
On a heading, that is the project's sessions, and point moves to the
next heading; on a session line, point moves to the next line."
  (let* ((group (agent-shell-deck-dashboard--heading-group))
         (buffers (if group
                      (agent-shell-deck-dashboard--group-buffers (car group))
                    (list (agent-shell-deck-dashboard--require-id)))))
    (setq agent-shell-deck-dashboard--marked
          (if mark
              (seq-uniq (append agent-shell-deck-dashboard--marked buffers))
            (seq-difference agent-shell-deck-dashboard--marked buffers)))
    (agent-shell-deck-dashboard--print)
    (if group
        (progn (agent-shell-deck-dashboard--goto-group (car group))
               (ignore-errors (agent-shell-deck-dashboard-next-project)))
      (forward-line 1))))

(defun agent-shell-deck-dashboard-mark ()
  "Mark the session at point, or on a heading, all sessions of the project."
  (interactive nil agent-shell-deck-dashboard-mode)
  (agent-shell-deck-dashboard--set-marks t))

(defun agent-shell-deck-dashboard-unmark ()
  "Unmark the session at point, or on a heading, all sessions of the project."
  (interactive nil agent-shell-deck-dashboard-mode)
  (agent-shell-deck-dashboard--set-marks nil))

(defun agent-shell-deck-dashboard-unmark-all ()
  "Unmark every session."
  (interactive nil agent-shell-deck-dashboard-mode)
  (setq agent-shell-deck-dashboard--marked nil)
  (agent-shell-deck-dashboard--print))

(defun agent-shell-deck-dashboard-toggle-fold ()
  "Fold or unfold the project at point, from its heading or any session.
A folded project shows its heading only."
  (interactive nil agent-shell-deck-dashboard-mode)
  (let ((root (car (or (agent-shell-deck-dashboard--group-at-point)
                       (user-error "No project here")))))
    (setq agent-shell-deck-dashboard--folded
          (if (member root agent-shell-deck-dashboard--folded)
              (delete root agent-shell-deck-dashboard--folded)
            (cons root agent-shell-deck-dashboard--folded)))
    (agent-shell-deck-dashboard--print)
    (agent-shell-deck-dashboard--goto-group root)))

(defun agent-shell-deck-dashboard-toggle-fold-all ()
  "Fold every project, or unfold them all if all are folded."
  (interactive nil agent-shell-deck-dashboard-mode)
  (let ((root (car (agent-shell-deck-dashboard--group-at-point)))
        (roots (mapcar #'car (agent-shell-deck-dashboard-group
                              (agent-shell-deck-dashboard--listed (agent-shell-deck-sessions))))))
    (setq agent-shell-deck-dashboard--folded
          (unless (seq-every-p (lambda (r) (member r agent-shell-deck-dashboard--folded)) roots)
            roots))
    (agent-shell-deck-dashboard--print)
    (agent-shell-deck-dashboard--goto-group root)))

(defun agent-shell-deck-dashboard--next-heading (direction)
  "Move to the next project heading in DIRECTION, 1 or -1."
  (let ((pos (save-excursion
               (forward-line 0)
               (let (found)
                 (while (and (not found) (zerop (forward-line direction)) (not (eobp)))
                   (when (agent-shell-deck-dashboard--heading-group)
                     (setq found (point))))
                 found))))
    (goto-char (or pos (user-error "No %s project" (if (> direction 0) "next" "previous"))))))

(defun agent-shell-deck-dashboard-next-project ()
  "Move to the heading of the next project."
  (interactive nil agent-shell-deck-dashboard-mode)
  (agent-shell-deck-dashboard--next-heading 1))

(defun agent-shell-deck-dashboard-previous-project ()
  "Move to the heading of the previous project."
  (interactive nil agent-shell-deck-dashboard-mode)
  (agent-shell-deck-dashboard--next-heading -1))

;;;; Commands

;;;###autoload
(defun agent-shell-deck ()
  "Show the agent-shell session dashboard.
Enables `agent-shell-deck-mode' so the dashboard stays current."
  (interactive)
  (agent-shell-deck--ensure-mode)
  (let ((buffer (agent-shell-deck-dashboard-buffer agent-shell-deck-dashboard-buffer-name)))
    (pop-to-buffer-same-window buffer)
    ;; Redraw once shown, to fit the window.
    (with-current-buffer buffer
      (agent-shell-deck-dashboard--print))))

(defun agent-shell-deck-dashboard--require-id ()
  "Return the shell buffer on this line or signal a user error."
  (or (agent-shell-deck--session-at-point)
      (user-error "No session on this line")))

(defun agent-shell-deck-dashboard-visit-other-window ()
  "Show the session on this line in another window and select it.
If its project has a workspace tab, that is where it is shown."
  (interactive nil agent-shell-deck-dashboard-mode)
  (select-window (agent-shell-deck--display-other-window
                  (agent-shell-deck-dashboard--require-id) t)))

(defun agent-shell-deck-dashboard-display ()
  "Show the session on this line in another window, keeping point here.
The session is shown in this tab even if its project has a workspace
tab, which would take point away."
  (interactive nil agent-shell-deck-dashboard-mode)
  (agent-shell-deck--display-other-window (agent-shell-deck-dashboard--require-id)))

(defun agent-shell-deck-dashboard-sort ()
  "Sort sessions within their projects by the column at point.
Like `tabulated-list-sort', then redrawn in the current layout."
  (interactive nil agent-shell-deck-dashboard-mode)
  (call-interactively #'tabulated-list-sort)
  (agent-shell-deck-dashboard--print))

(provide 'agent-shell-deck-dashboard)
;;; agent-shell-deck-dashboard.el ends here
