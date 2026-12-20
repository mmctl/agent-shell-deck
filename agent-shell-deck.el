;;; agent-shell-deck.el --- Dashboard and workspace for agent-shell sessions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Matthias Meijers

;; Author: Matthias Meijers <kernel@mmeijers.com>
;; URL: https://github.com/mmctl/agent-shell-deck
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1") (agent-shell "1.0.10"))
;; Keywords: tools, convenience, processes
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

;; agent-shell-deck supervises several concurrent agent-shell sessions:
;; a dashboard listing every session with its state, a record of which
;; sessions need you, an optional tab-bar workspace, and Git worktree
;; support for running agents on separate checkouts.  It is a frontend
;; only: agents and ACP stay in agent-shell.
;;
;; This file holds the session model, event tracking, attention
;; bookkeeping and the commands shared by the dashboard and the
;; workspace.  Entry points:
;;
;;   `agent-shell-deck'               open the dashboard
;;   `agent-shell-deck-workspace'     switch to the workspace tab
;;   `agent-shell-deck-next'          visit the next session needing you
;;   `agent-shell-deck-worktree-new'  start an agent in a new worktree
;;   `agent-shell-deck-command-map'   prefix map to bind to a key
;;   `agent-shell-deck-mode'          global tracking mode
;;
;; The state model and acknowledgement rules are described in the
;; docstrings of `agent-shell-deck-session-state' and
;; `agent-shell-deck-acknowledge-on-visit', and in docs/manual.md.

;;; Code:

(require 'agent-shell-deck-compat)
(require 'cl-lib)
(require 'map)
(require 'project)
(require 'seq)

;;;; Customization

(defgroup agent-shell-deck nil
  "Supervise multiple agent-shell sessions."
  :group 'agent-shell
  :prefix "agent-shell-deck-")

;; The other files' options belong to this group; `customize-group'
;; loads these files to show them.
;;;###autoload
(custom-add-load 'agent-shell-deck 'agent-shell-deck-dashboard)
;;;###autoload
(custom-add-load 'agent-shell-deck 'agent-shell-deck-workspace)
;;;###autoload
(custom-add-load 'agent-shell-deck 'agent-shell-deck-worktree)

(defcustom agent-shell-deck-acknowledge-on-visit t
  "Whether selecting a session's window acknowledges it.
When non-nil, a session marked as unread or failed is acknowledged as
soon as its shell or viewport buffer becomes the buffer of the selected
window.  When nil, acknowledge with `agent-shell-deck-acknowledge' or by
submitting new input."
  :type 'boolean)

(defcustom agent-shell-deck-notifiers
  (let ((both (cons 'agent-shell-deck-notify-echo
                    (and (featurep 'dbusbind) '(agent-shell-deck-notify-desktop)))))
    `((permission ,@both)
      (input ,@both)
      (failed ,@both)
      (exited ,@both)
      (reminder ,@both)
      (unread agent-shell-deck-notify-echo)))
  "Notifiers to call for each kind of notification.
An alist from a notification kind to a list of functions.  The kinds
are:

  `permission'  the agent asks for permission to run a tool
  `input'       the agent asks a question
  `unread'      a turn completed
  `failed'      a request failed
  `exited'      the agent process exited
  `reminder'    a permission request or question is still unanswered
                after `agent-shell-idle-timeout' seconds

Each function is called with the shell buffer, the kind, and a one-line
detail or nil: the tool call, the question, why the turn stopped (nil
when the agent simply finished), the error, or for `reminder' what is
awaited.  `agent-shell-deck-notification-text' formats the kind and
detail as one line.  A kind missing from the alist is not notified, and
nil turns notifications off.  No notification is sent for the session
in the selected window of a focused frame.

By default, every kind is shown in the echo area, and all but `unread'
also as a desktop notification (`agent-shell-deck-notify-desktop') when
Emacs has D-Bus support."
  :type '(alist :key-type (choice (const :tag "Permission requested" permission)
                                  (const :tag "Question asked" input)
                                  (const :tag "Turn completed" unread)
                                  (const :tag "Request failed" failed)
                                  (const :tag "Agent exited" exited)
                                  (const :tag "Still unanswered" reminder))
                :value-type (repeat (choice (function-item agent-shell-deck-notify-echo)
                                            (function-item agent-shell-deck-notify-desktop)
                                            function))))

(defcustom agent-shell-deck-notify-desktop-unfocused-only t
  "Whether desktop notifications are shown only while Emacs has no focus.
When non-nil, `agent-shell-deck-notify-desktop' shows nothing while an
Emacs frame has input focus; the echo area and the mode line serve then.
A frame whose focus Emacs does not know (some text terminals) counts as
unfocused."
  :type 'boolean)

(defcustom agent-shell-deck-mode-line t
  "Whether `agent-shell-deck-mode' shows an attention count.
The indicator is added to `global-mode-string', which most mode lines
display, and is empty while no session needs attention.  Setting this
with `customize' or `setopt' applies at once."
  :type 'boolean
  :initialize #'custom-initialize-default
  :set (lambda (symbol value)
         (set-default-toplevel-value symbol value)
         (when (bound-and-true-p agent-shell-deck-mode)
           (agent-shell-deck--place-mode-line))))

;;;; Faces

(defface agent-shell-deck-permission
  '((t :inherit error :weight bold))
  "Face for sessions waiting on a permission decision.")

(defface agent-shell-deck-input
  '((t :inherit error :weight bold))
  "Face for sessions waiting on an answer to an agent question.")

(defface agent-shell-deck-failed
  '((t :inherit error))
  "Face for sessions whose last request failed.")

(defface agent-shell-deck-exited
  '((t :inherit error :slant italic))
  "Face for sessions whose agent process has exited.")

(defface agent-shell-deck-unread
  '((t :inherit success :weight bold))
  "Face for sessions with a completed turn not yet reviewed.")

(defface agent-shell-deck-working
  '((t :inherit warning))
  "Face for sessions whose agent is processing.")

(defface agent-shell-deck-starting
  '((t :inherit shadow))
  "Face for sessions still initializing.")

(defface agent-shell-deck-ready
  '((t :inherit default))
  "Face for idle sessions.")

(defface agent-shell-deck-mode-line
  '((t :inherit (warning bold)))
  "Face for the mode-line attention count.")

;;;; Session model

(defconst agent-shell-deck-states
  '((permission "permission" agent-shell-deck-permission "!")
    (input      "question"   agent-shell-deck-input      "?")
    (failed     "failed"     agent-shell-deck-failed     "x")
    (exited     "exited"     agent-shell-deck-exited     "-")
    (unread     "review"     agent-shell-deck-unread     "*")
    (working    "working"    agent-shell-deck-working    "~")
    (starting   "starting"   agent-shell-deck-starting   ".")
    (ready      "ready"      agent-shell-deck-ready      " "))
  "Session states in priority order, with display label, face and glyph.
Glyphs are single ASCII characters, so they have the same width in
every font.")

(cl-defstruct (agent-shell-deck-location
               (:constructor agent-shell-deck-location--create)
               (:copier nil))
  "Where a session runs: its project and, if any, Git worktree."
  (root nil :documentation "Project root, or nil.
For a linked worktree, the root of its repository.")
  (name nil :documentation "Display name of the project, or nil.")
  (gitdir nil :documentation "Git directory of the worktree, or nil.")
  (worktree nil :documentation "Root of the linked worktree, or nil.
Nil for the main worktree and outside Git."))

(cl-defstruct (agent-shell-deck-session
               (:constructor agent-shell-deck-session--create)
               (:copier nil))
  "Snapshot of one agent shell, built by `agent-shell-deck-sessions'."
  (buffer nil :documentation "The shell buffer.")
  (name nil :documentation "Buffer name.")
  (title nil :documentation "Session title, or nil.")
  (directory nil :documentation "Working directory.")
  (location nil :documentation "An `agent-shell-deck-location'.")
  (branch nil :documentation "Checked-out branch or short commit, or nil.")
  (agent nil :documentation "Agent display name, or nil.")
  (model nil :documentation "Model name, or nil.")
  (status nil :documentation "Live status, see `agent-shell-deck--status'.")
  (mark nil :documentation "Attention mark: nil, `unread' or `failed'.")
  (detail nil :documentation "Text explaining the mark, or nil.")
  (changed nil :documentation "Time the session entered its state."))

(defun agent-shell-deck-session-state (session)
  "Return the displayed state of SESSION, a key of `agent-shell-deck-states'.
Live conditions that need action or show progress take precedence over
the attention mark; the mark takes precedence over `starting' and
`ready'."
  (let ((status (agent-shell-deck-session-status session)))
    (cond ((memq status '(permission input exited working)) status)
          ((agent-shell-deck-session-mark session))
          (t status))))

(defun agent-shell-deck-session-attention-p (session)
  "Return non-nil if SESSION needs the user."
  (let ((state (agent-shell-deck-session-state session)))
    (or (memq state '(permission input failed unread))
        (and (eq state 'exited) (agent-shell-deck-session-mark session)))))

(defun agent-shell-deck-state-priority (state)
  "Return the sort rank of STATE; lower is more urgent."
  (or (seq-position (mapcar #'car agent-shell-deck-states) state)
      (length agent-shell-deck-states)))

(defun agent-shell-deck-state-label (state)
  "Return STATE's label, propertized with its face."
  (pcase-let ((`(,label ,face) (alist-get state agent-shell-deck-states)))
    (propertize (or label (format "%s" state)) 'face face)))

(defun agent-shell-deck-state-glyph (state)
  "Return STATE's one-character glyph, with its face and its label as help."
  (pcase-let ((`(,label ,face ,glyph) (alist-get state agent-shell-deck-states)))
    (propertize (or glyph " ") 'face face 'help-echo (or label (format "%s" state)))))

(defun agent-shell-deck-session-before-p (a b)
  "Return non-nil if session A sorts before session B.
Sessions needing attention come first, then by state priority; within a
state, the one that changed earliest comes first."
  (let ((ra (if (agent-shell-deck-session-attention-p a) 0 1))
        (rb (if (agent-shell-deck-session-attention-p b) 0 1)))
    (if (/= ra rb)
        (< ra rb)
      (let ((pa (agent-shell-deck-state-priority (agent-shell-deck-session-state a)))
            (pb (agent-shell-deck-state-priority (agent-shell-deck-session-state b))))
        (if (/= pa pb)
            (< pa pb)
          (time-less-p (or (agent-shell-deck-session-changed a) 0)
                       (or (agent-shell-deck-session-changed b) 0)))))))

(defun agent-shell-deck-sort-sessions (sessions)
  "Return SESSIONS sorted with `agent-shell-deck-session-before-p'."
  (sort (copy-sequence sessions) #'agent-shell-deck-session-before-p))

;;;; Location: project, repository and worktree

(defvar agent-shell-deck--location-cache (make-hash-table :test #'equal)
  "Map from directory to its `agent-shell-deck-location'.
Locations are static per directory; clear with
`agent-shell-deck-clear-cache'.")

(defun agent-shell-deck-clear-cache ()
  "Forget cached project and repository locations."
  (clrhash agent-shell-deck--location-cache))

(defun agent-shell-deck--read-file (file)
  "Return the trimmed contents of FILE, or nil if it cannot be read."
  (ignore-errors
    (with-temp-buffer
      (insert-file-contents file)
      (string-trim (buffer-string)))))

(defun agent-shell-deck--dir-name (directory)
  "Return the last component of DIRECTORY."
  (file-name-nondirectory (directory-file-name directory)))

(defun agent-shell-deck--git-location (directory)
  "Return the Git location of DIRECTORY, or nil outside Git.
It has the Git directory, and for a linked worktree, the worktree and
its repository's root and name.  Reads the .git entries directly
instead of running git, so building a dashboard never starts processes."
  (when-let* ((top (locate-dominating-file directory ".git")))
    (let ((top (file-name-as-directory (expand-file-name top)))
          (dotgit (expand-file-name ".git" top)))
      (if (file-directory-p dotgit)
          (agent-shell-deck-location--create :gitdir dotgit)
        ;; A .git file: linked worktree or submodule.
        (when-let* ((contents (agent-shell-deck--read-file dotgit))
                    ((string-prefix-p "gitdir:" contents))
                    (gitdir (expand-file-name
                             (string-trim (substring contents 7)) top)))
          (if-let* ((common (agent-shell-deck--read-file
                             (expand-file-name "commondir" gitdir))))
              (let* ((common (directory-file-name (expand-file-name common gitdir)))
                     (root (file-name-as-directory
                            (if (equal (file-name-nondirectory common) ".git")
                                (file-name-directory common)
                              common))))
                (agent-shell-deck-location--create
                 :root root :name (agent-shell-deck--dir-name root)
                 :gitdir gitdir :worktree top))
            (agent-shell-deck-location--create :gitdir gitdir)))))))

(defun agent-shell-deck--compute-location (directory)
  "Return the location of DIRECTORY, uncached.
The project is the one `project-current' finds, so sessions are grouped
as project.el and its backends group files.  A linked Git worktree,
which project.el takes for a project of its own, is grouped with its
repository instead."
  (if (file-remote-p directory)
      (agent-shell-deck-location--create)
    (let* ((location (or (agent-shell-deck--git-location directory)
                         (agent-shell-deck-location--create)))
           (project (condition-case err
                        (project-current nil directory)
                      ;; Runs inside every update; the result is cached,
                      ;; so this is reported once per directory.
                      (error
                       (display-warning
                        'agent-shell-deck
                        (format "Cannot find the project of %s, grouping it with no project: %s"
                                directory (error-message-string err)))
                       nil)))
           (root (when project
                   (file-name-as-directory (expand-file-name (project-root project))))))
      (unless (and root (equal root (agent-shell-deck-location-worktree location)))
        (setf (agent-shell-deck-location-root location) root
              (agent-shell-deck-location-name location) (when project
                                                          (project-name project))))
      location)))

(defun agent-shell-deck-location (directory)
  "Return the `agent-shell-deck-location' of DIRECTORY.
Remote directories are not inspected: probing them would block."
  (let ((directory (file-name-as-directory (expand-file-name directory))))
    (or (gethash directory agent-shell-deck--location-cache)
        (puthash directory (agent-shell-deck--compute-location directory)
                 agent-shell-deck--location-cache))))

(defun agent-shell-deck--git-branch (gitdir)
  "Return the branch checked out in GITDIR, a short commit, or nil.
Nil also for a reftable repository, whose HEAD file is only a stub."
  (when-let* ((head (agent-shell-deck--read-file (expand-file-name "HEAD" gitdir))))
    (cond ((equal head "ref: refs/heads/.invalid") nil)
          ((string-prefix-p "ref: refs/heads/" head) (substring head 16))
          (t (substring head 0 (min 7 (length head)))))))

;;;; Tracking state kept in shell buffers

(defvar-local agent-shell-deck--token nil
  "Event subscription token of this shell, or nil if untracked.")

(defvar-local agent-shell-deck--mark nil
  "Attention mark of this shell: nil, `unread' or `failed'.")

(defvar-local agent-shell-deck--detail nil
  "Text explaining `agent-shell-deck--mark', or nil.")

(defvar-local agent-shell-deck--changed nil
  "Time this shell entered its current state.
Updated by state-changing events only: input, turn end, requests and
their answers, errors and exit.")

(defvar-local agent-shell-deck--pending nil
  "Pending agent requests of this shell, as (REQUEST-ID . KIND).
KIND is `permission' or `input'.")

(defvar-local agent-shell-deck--exited nil
  "Non-nil once this shell's agent process has exited.")

(defconst agent-shell-deck--tracking-variables
  '(agent-shell-deck--token agent-shell-deck--mark agent-shell-deck--detail
    agent-shell-deck--changed agent-shell-deck--pending
    agent-shell-deck--exited)
  "Buffer-local variables holding a shell's tracking state.")

(defun agent-shell-deck--status (buffer)
  "Return the live status of shell BUFFER.
One of `exited', `starting', `working', `permission', `input' or
`ready'.  A blocked shell is `input' only if every request it is known
to wait on is an agent question; otherwise `permission'."
  (let ((process (agent-shell-deck-compat-process buffer)))
    (cond
     ((or (buffer-local-value 'agent-shell-deck--exited buffer)
          (and process (not (process-live-p process))))
      'exited)
     ((not (agent-shell-deck-compat-initialized-p buffer)) 'starting)
     (t
      (pcase (agent-shell-deck-compat-status buffer)
        ('busy 'working)
        ('blocked
         (let ((pending (buffer-local-value 'agent-shell-deck--pending buffer)))
           (if (and pending (seq-every-p (lambda (p) (eq (cdr p) 'input)) pending))
               'input
             'permission)))
        (_ 'ready))))))

(defun agent-shell-deck-session (buffer)
  "Return a fresh `agent-shell-deck-session' snapshot of shell BUFFER."
  (let* ((directory (buffer-local-value 'default-directory buffer))
         (location (agent-shell-deck-location directory)))
    (agent-shell-deck-session--create
     :buffer buffer
     :name (buffer-name buffer)
     :title (agent-shell-deck-compat-title buffer)
     :directory directory
     :location location
     :branch (when-let* ((gitdir (agent-shell-deck-location-gitdir location)))
               (agent-shell-deck--git-branch gitdir))
     :agent (agent-shell-deck-compat-agent-name buffer)
     :model (agent-shell-deck-compat-model buffer)
     :status (agent-shell-deck--status buffer)
     :mark (buffer-local-value 'agent-shell-deck--mark buffer)
     :detail (buffer-local-value 'agent-shell-deck--detail buffer)
     :changed (buffer-local-value 'agent-shell-deck--changed buffer))))

(defun agent-shell-deck-sessions ()
  "Return snapshots of all live agent shells, most recently used first."
  (mapcar #'agent-shell-deck-session (agent-shell-deck-compat-buffers)))

;;;; Notifications

(defun agent-shell-deck--watched-p (buffer)
  "Return non-nil if the user is looking at shell BUFFER.
That is, BUFFER or its viewport is in the selected window and that
window's frame has, or may have, input focus."
  (let ((window (selected-window)))
    (and (eq (agent-shell-deck-compat-shell-for-buffer (window-buffer window))
             buffer)
         (frame-focus-state (window-frame window)))))

(defun agent-shell-deck-notification-text (kind detail)
  "Return one line describing a notification of KIND with DETAIL.
KIND and DETAIL are as passed to the functions in
`agent-shell-deck-notifiers'."
  (if (eq kind 'reminder)
      (concat "still waiting" (and detail (concat " for " detail)))
    (let ((label (pcase kind
                   ('permission "permission requested")
                   ('input "agent asks a question")
                   ('unread "turn complete")
                   ('failed "failed")
                   ('exited "agent process exited")
                   (_ (format "%s" kind)))))
      (if detail (concat label ": " detail) label))))

(defun agent-shell-deck-notify-echo (buffer kind detail)
  "Show the KIND notification with DETAIL about shell BUFFER in the echo area."
  (message "%s: %s" (buffer-name buffer)
           (agent-shell-deck-notification-text kind detail)))

;;;; Desktop notifications

(declare-function notifications-notify "notifications")
(declare-function notifications-close-notification "notifications")
(declare-function notifications-get-capabilities "notifications")
(declare-function dbus-ping "dbus")

(defvar agent-shell-deck--desktop-notifications nil
  "Alist from shell buffer to the id of its shown desktop notification.")

(defun agent-shell-deck--emacs-focused-p ()
  "Return non-nil if an Emacs frame is known to have input focus."
  (seq-some (lambda (frame) (eq (frame-focus-state frame) t)) (frame-list)))

(defun agent-shell-deck--usable-frame-p (frame)
  "Return non-nil if FRAME can show a session to the user.
The invisible initial frame of a daemon cannot.  `frame-initial-p' is
Emacs 31 only, so its terminal name is compared instead."
  (and (frame-visible-p frame)
       (not (equal (terminal-name (frame-terminal frame)) "initial_terminal"))))

(defun agent-shell-deck--desktop-visit (buffer)
  "Show shell BUFFER, from a click on its desktop notification."
  (let ((frame (seq-find #'agent-shell-deck--usable-frame-p
                         (cons (selected-frame) (frame-list)))))
    (cond ((not (buffer-live-p buffer))
           (message "That agent session no longer exists"))
          ((not frame)
           (message "No Emacs frame to show %s in; open one with emacsclient -c"
                    (buffer-name buffer)))
          (t (select-frame-set-input-focus frame)
             (agent-shell-deck--show buffer)))))

(defun agent-shell-deck--desktop-forget (buffer id)
  "Forget desktop notification ID of shell BUFFER, closed by the user or server."
  (when (eql (alist-get buffer agent-shell-deck--desktop-notifications) id)
    (setf (alist-get buffer agent-shell-deck--desktop-notifications nil 'remove) nil)))

(defun agent-shell-deck--escape-markup (text)
  "Return TEXT with the characters notification markup reserves escaped."
  (replace-regexp-in-string
   "[&<>]" (lambda (c) (pcase c ("&" "&amp;") ("<" "&lt;") (_ "&gt;"))) text t t))

(defvar agent-shell-deck--desktop-capabilities 'unknown
  "Capabilities of the desktop notification service, once asked.
`unknown' until the first desktop notification, `unavailable' if no
service answered.")

(defun agent-shell-deck--desktop-capabilities ()
  "Return the notification service's capabilities, or `unavailable'.
Asked once, until `agent-shell-deck-mode' is turned off: without a
session bus or notification server (over SSH, in a container), every
notification would fail, and notifications.el would print each failure
over the echo-area notification.  A missing service is warned about
once."
  (when (eq agent-shell-deck--desktop-capabilities 'unknown)
    (setq agent-shell-deck--desktop-capabilities
          (if (and (featurep 'dbusbind)
                   (require 'notifications nil t)
                   (dbus-ping :session "org.freedesktop.Notifications" 1000))
              (notifications-get-capabilities)
            (display-warning
             'agent-shell-deck
             "No desktop notification service answers on the D-Bus session bus, so \
desktop notifications are off.  To stop trying, remove \
`agent-shell-deck-notify-desktop' from `agent-shell-deck-notifiers'.")
            'unavailable)))
  agent-shell-deck--desktop-capabilities)

(defun agent-shell-deck-notify-desktop (buffer kind detail)
  "Show the KIND notification with DETAIL about shell BUFFER on the desktop.
Uses the freedesktop notification service over D-Bus.  Nothing is shown
while an Emacs frame has focus, if
`agent-shell-deck-notify-desktop-unfocused-only' is non-nil.  A session
has at most one notification: a new one replaces it, and it is closed
once the session no longer needs attention.  Clicking it shows the
session."
  (unless (or (and agent-shell-deck-notify-desktop-unfocused-only
                   (agent-shell-deck--emacs-focused-p))
              (eq (agent-shell-deck--desktop-capabilities) 'unavailable))
    (let* ((text (agent-shell-deck-notification-text kind detail))
           (previous (alist-get buffer agent-shell-deck--desktop-notifications))
           (id (apply #'notifications-notify
                      :title (buffer-name buffer)
                      :body (if (memq :body-markup (agent-shell-deck--desktop-capabilities))
                                (agent-shell-deck--escape-markup text)
                              text)
                      :urgency 'normal
                      :actions '("default" "Visit")
                      ;; A replacement keeps the id and its handlers;
                      ;; notifications.el would add another pair per call.
                      (if previous
                          (list :replaces-id previous)
                        (list :on-action (lambda (_id _key)
                                           (agent-shell-deck--desktop-visit buffer))
                              :on-close (lambda (id _reason)
                                          (agent-shell-deck--desktop-forget buffer id)))))))
      ;; notifications.el reports a failed call itself and returns nil.
      (when id
        (setf (alist-get buffer agent-shell-deck--desktop-notifications) id)))))

(defun agent-shell-deck--desktop-close (buffers)
  "Close the desktop notifications of BUFFERS, or of all sessions if t."
  (dolist (entry agent-shell-deck--desktop-notifications)
    (when (or (eq buffers t) (memq (car entry) buffers))
      (setq agent-shell-deck--desktop-notifications
            (delq entry agent-shell-deck--desktop-notifications))
      (condition-case err
          (notifications-close-notification (cdr entry))
        (error
         (display-warning
          'agent-shell-deck
          (format "Cannot close the desktop notification of %s: %s"
                  (if (buffer-live-p (car entry)) (buffer-name (car entry)) "a killed session")
                  (error-message-string err))))))))

(defun agent-shell-deck--desktop-retract (sessions)
  "Close desktop notifications of sessions not needing attention in SESSIONS.
Sessions missing from SESSIONS were killed."
  (when agent-shell-deck--desktop-notifications
    (let ((waiting (mapcar #'agent-shell-deck-session-buffer
                           (seq-filter #'agent-shell-deck-session-attention-p sessions))))
      (agent-shell-deck--desktop-close
       (seq-remove (lambda (buffer) (memq buffer waiting))
                   (mapcar #'car agent-shell-deck--desktop-notifications))))))

(defun agent-shell-deck--notify (buffer kind &optional detail)
  "Send the KIND notification with DETAIL about shell BUFFER.
Calls the notifiers `agent-shell-deck-notifiers' lists for KIND, unless
the user is watching BUFFER.  An error in a notifier is reported, not
raised: this runs from event handlers, timers and process sentinels,
whose remaining bookkeeping must still happen."
  (unless (agent-shell-deck--watched-p buffer)
    (dolist (notifier (alist-get kind agent-shell-deck-notifiers))
      (condition-case err
          (funcall notifier buffer kind detail)
        (error
         (display-warning
          'agent-shell-deck
          (format "Notifier %S failed on `%s' for %s: %s; fix it or remove it \
from `agent-shell-deck-notifiers'"
                  notifier kind (buffer-name buffer) (error-message-string err))))))))

(defun agent-shell-deck--first-line (text)
  "Return the first non-blank line of TEXT, trimmed, or nil if none."
  (and (stringp text)
       (car (split-string text "\n" t "[ \t\r]+"))))

(defun agent-shell-deck--stop-reason-text (reason)
  "Return why a turn stopped with ACP stop REASON, or nil if it just ended."
  (pcase reason
    ((or 'nil "end_turn") nil)
    ("max_tokens" "token limit reached")
    ("max_turn_requests" "request limit reached")
    ("refusal" "refused")
    (_ reason)))

(defun agent-shell-deck--remind (buffer request detail)
  "Send a reminder about REQUEST of shell BUFFER, if it is still pending.
REQUEST is the entry of `agent-shell-deck--pending' recorded when the
request arrived; DETAIL describes what is awaited."
  (when (and (buffer-live-p buffer)
             (memq request (buffer-local-value 'agent-shell-deck--pending buffer)))
    (agent-shell-deck--notify buffer 'reminder detail)))

(defun agent-shell-deck--request (buffer request-id kind detail)
  "Record the pending request REQUEST-ID of KIND for shell BUFFER.
KIND is `permission' or `input'; DETAIL describes the request.  Notify
now, and arrange a reminder after agent-shell's idle timeout for the
request.  The deck keeps its own timer because agent-shell cancels its
`idle' event on any tool call update, including updates for other tool
calls arriving while the request waits."
  (let ((request (cons request-id kind)))
    (with-current-buffer buffer
      (push request agent-shell-deck--pending))
    (agent-shell-deck--notify buffer kind detail)
    (condition-case err
        (run-at-time (agent-shell-deck-compat-idle-timeout
                      (if (eq kind 'permission) 'permission-request 'elicitation-request))
                     nil #'agent-shell-deck--remind buffer request
                     (concat (if (eq kind 'permission) "permission" "an answer")
                             (and detail (concat ": " detail))))
      (error
       (display-warning
        'agent-shell-deck
        (format "Cannot schedule a reminder for %s: %s; check \
`agent-shell-idle-timeout'"
                (buffer-name buffer) (error-message-string err)))))))

;;;; Event handling

(defun agent-shell-deck--set-mark (buffer mark detail)
  "Mark shell BUFFER with MARK and DETAIL, unless the user is watching it.
A `failed' mark is set regardless, since an error is easy to miss even
in a visible buffer.  When `agent-shell-deck-acknowledge-on-visit' is
nil, watching does not count as reviewing, so every mark is set.  A mark
set is notified with MARK as the kind."
  (with-current-buffer buffer
    (when (or (eq mark 'failed)
              (not agent-shell-deck-acknowledge-on-visit)
              (not (agent-shell-deck--watched-p buffer)))
      (setq agent-shell-deck--mark mark
            agent-shell-deck--detail detail)
      (agent-shell-deck--notify buffer mark (agent-shell-deck--first-line detail)))))

(defun agent-shell-deck--handle-event (buffer type data)
  "Update the tracking state of shell BUFFER for event TYPE with DATA."
  (when (buffer-live-p buffer)
    (with-current-buffer buffer
      (let ((request-id (map-elt data :request-id))
            (state-change t))
        (pcase type
          ;; Pending requests stay: input steered into a blocked turn
          ;; leaves them open upstream.  Input submitted to an idle
          ;; shell finds none, since the turn's end cleared them.
          ('input-submitted
           (setq agent-shell-deck--mark nil
                 agent-shell-deck--detail nil))
          ('turn-complete
           (setq agent-shell-deck--pending nil)
           (let ((reason (map-elt data :stop-reason)))
             (unless (equal reason "cancelled")
               (agent-shell-deck--set-mark
                buffer 'unread (agent-shell-deck--stop-reason-text reason)))))
          ('permission-request
           (pcase-let ((`(,title . ,tool-kind) (agent-shell-deck-compat-tool-call data)))
             (agent-shell-deck--request
              buffer request-id 'permission
              (when-let* ((title (agent-shell-deck--first-line title)))
                (if tool-kind (format "%s (%s)" title tool-kind) title)))))
          ('elicitation-request
           (agent-shell-deck--request
            buffer request-id 'input
            (agent-shell-deck--first-line (agent-shell-deck-compat-question data))))
          ((or 'permission-response 'elicitation-response)
           (setq agent-shell-deck--pending
                 (assoc-delete-all request-id agent-shell-deck--pending)))
          ('error
           (setq agent-shell-deck--pending nil)
           (agent-shell-deck--set-mark buffer 'failed (map-elt data :message)))
          ;; Title, model and lifecycle events change what is displayed
          ;; but not how long the session has been in its state.
          (_ (setq state-change nil)))
        (when state-change
          (setq agent-shell-deck--changed (current-time)))))
    (agent-shell-deck-compat-watch-process buffer #'agent-shell-deck--on-exit)
    (agent-shell-deck--schedule-update)))

(defvar agent-shell-deck-mode)

(defun agent-shell-deck--on-exit (buffer)
  "Record that the agent process of shell BUFFER has exited.
An unacknowledged failure is kept as the reason: an agent dying in a
turn first fails its request, with the exit status in the message."
  (when (and agent-shell-deck-mode (buffer-live-p buffer))
    (let ((detail (with-current-buffer buffer
                    (or (and (eq agent-shell-deck--mark 'failed) agent-shell-deck--detail)
                        "agent process exited"))))
      (with-current-buffer buffer
        (setq agent-shell-deck--exited t
              agent-shell-deck--pending nil
              agent-shell-deck--changed (current-time)
              agent-shell-deck--mark 'failed
              agent-shell-deck--detail detail))
      ;; Without a reason, the kind says it all.
      (agent-shell-deck--notify buffer 'exited
                                (unless (equal detail "agent process exited")
                                  (agent-shell-deck--first-line detail))))
    (agent-shell-deck--schedule-update)))

(defun agent-shell-deck--track (&optional buffer)
  "Start tracking shell BUFFER, by default the current buffer."
  (let ((buffer (or buffer (current-buffer))))
    (with-current-buffer buffer
      (unless agent-shell-deck--token
        (condition-case err
            (setq agent-shell-deck--token
                  (agent-shell-deck-compat-subscribe
                   buffer #'agent-shell-deck--handle-event))
          (error
           (display-warning
            'agent-shell-deck
            (format "Cannot track %s, its state will not update: %s"
                    (buffer-name buffer) (error-message-string err)))))
        (setq agent-shell-deck--changed (current-time))
        (add-hook 'kill-buffer-hook #'agent-shell-deck--schedule-update nil t)))
    (agent-shell-deck-compat-watch-process buffer #'agent-shell-deck--on-exit)
    (agent-shell-deck--schedule-update)))

(defun agent-shell-deck--untrack (buffer)
  "Stop tracking shell BUFFER and drop its tracking state."
  (with-current-buffer buffer
    (when agent-shell-deck--token
      (agent-shell-deck-compat-unsubscribe buffer agent-shell-deck--token))
    (remove-hook 'kill-buffer-hook #'agent-shell-deck--schedule-update t)
    (mapc #'kill-local-variable agent-shell-deck--tracking-variables)))

;;;; Acknowledgement

(defun agent-shell-deck--acknowledge (buffer)
  "Clear the attention mark of shell BUFFER; return non-nil if it had one."
  (with-current-buffer buffer
    (when agent-shell-deck--mark
      (setq agent-shell-deck--mark nil
            agent-shell-deck--detail nil)
      (agent-shell-deck--schedule-update)
      t)))

(defun agent-shell-deck--acknowledge-selected (&rest _)
  "Acknowledge the shell shown in the selected window, if any.
Runs from window change hooks and on focus changes, so it must be cheap."
  (when (and agent-shell-deck-acknowledge-on-visit
             (frame-focus-state))
    (when-let* ((shell (agent-shell-deck-compat-shell-for-buffer
                        (window-buffer (selected-window)))))
      (agent-shell-deck--acknowledge shell))))

;;;; Updates

(defvar agent-shell-deck-update-functions nil
  "Abnormal hook run after session state changes.
Each function receives the list of current `agent-shell-deck-session'
snapshots.  Runs from a timer, once per burst of agent events.")

(defvar agent-shell-deck--update-timer nil
  "Pending timer of `agent-shell-deck--run-update', or nil.")

(defun agent-shell-deck--schedule-update (&rest _)
  "Arrange to run `agent-shell-deck-update-functions' once, soon."
  (unless agent-shell-deck--update-timer
    (setq agent-shell-deck--update-timer
          (run-at-time 0 nil #'agent-shell-deck--run-update))))

(defun agent-shell-deck--prune-location-cache (sessions)
  "Forget cached locations of directories no session in SESSIONS uses.
Keeps the cache bounded in long-lived Emacs sessions, and lets a
directory's location be recomputed once it is in use again."
  (let ((live (mapcar (lambda (s) (file-name-as-directory
                                   (expand-file-name (agent-shell-deck-session-directory s))))
                      sessions)))
    (maphash (lambda (directory _)
               (unless (member directory live)
                 (remhash directory agent-shell-deck--location-cache)))
             agent-shell-deck--location-cache)))

(defun agent-shell-deck--run-update ()
  "Run `agent-shell-deck-update-functions' with fresh session snapshots."
  (setq agent-shell-deck--update-timer nil)
  (let ((sessions (agent-shell-deck-sessions)))
    (agent-shell-deck--prune-location-cache sessions)
    (agent-shell-deck--update-mode-line sessions)
    (agent-shell-deck--desktop-retract sessions)
    (run-hook-wrapped
     'agent-shell-deck-update-functions
     (lambda (function)
       (condition-case err
           (funcall function sessions)
         (error
          (display-warning
           'agent-shell-deck
           (format "Update function %S failed: %s"
                   function (error-message-string err)))))
       nil))))

(defun agent-shell-deck-refresh ()
  "Recompute all session state and update every view.
Also forgets cached project locations, so moved or deleted directories
are picked up."
  (interactive)
  (agent-shell-deck--ensure-mode)
  (agent-shell-deck-clear-cache)
  (agent-shell-deck--schedule-update))

;;;; Mode-line indicator

(defvar agent-shell-deck--mode-line-string nil
  "Attention indicator shown by `agent-shell-deck-mode-line-format'.")

(defvar agent-shell-deck-mode-line-format
  '(:eval agent-shell-deck--mode-line-string)
  "Mode-line construct showing how many sessions need attention.
`agent-shell-deck-mode' adds it to `global-mode-string' when
`agent-shell-deck-mode-line' is non-nil; it can also be placed in a
custom mode line directly.")
(put 'agent-shell-deck-mode-line-format 'risky-local-variable t)

(defvar-keymap agent-shell-deck--mode-line-map
  :doc "Keymap for the mode-line attention indicator."
  "<mode-line> <mouse-1>" #'agent-shell-deck-next
  "<mode-line> <mouse-3>" #'agent-shell-deck)

(defun agent-shell-deck--remove-mode-line ()
  "Remove the indicator from `global-mode-string'."
  (when (consp global-mode-string)
    (setq global-mode-string
          (delq 'agent-shell-deck-mode-line-format global-mode-string)))
  (force-mode-line-update t))

(defun agent-shell-deck--place-mode-line ()
  "Add the indicator to `global-mode-string', or remove it, per the option."
  (if (not agent-shell-deck-mode-line)
      (agent-shell-deck--remove-mode-line)
    (unless (memq 'agent-shell-deck-mode-line-format (ensure-list global-mode-string))
      ;; A list is a sequence of constructs only if it starts with a
      ;; string or a list; otherwise it is one construct (a conditional,
      ;; `:eval', ...), so wrap it.
      (setq global-mode-string
            (append (if (and (consp global-mode-string)
                             (or (stringp (car global-mode-string))
                                 (consp (car global-mode-string))))
                        global-mode-string
                      (delq nil (list "" global-mode-string)))
                    '(agent-shell-deck-mode-line-format)))
      (force-mode-line-update t))))

(defun agent-shell-deck--update-mode-line (sessions)
  "Update the mode-line indicator from SESSIONS.
Without `agent-shell-deck-mode', nothing is tracked, so nothing is shown."
  (let ((waiting (and agent-shell-deck-mode
                      (seq-filter #'agent-shell-deck-session-attention-p sessions))))
    (setq agent-shell-deck--mode-line-string
          (when waiting
            (propertize
             (format " Deck:%d" (length waiting))
             'face 'agent-shell-deck-mode-line
             'mouse-face 'mode-line-highlight
             'local-map agent-shell-deck--mode-line-map
             'help-echo
             (concat "Sessions needing attention:\n"
                     (mapconcat
                      (lambda (s)
                        (format "  %s  %s" (agent-shell-deck-session-name s)
                                (substring-no-properties
                                 (agent-shell-deck-state-label
                                  (agent-shell-deck-session-state s)))))
                      (agent-shell-deck-sort-sessions waiting) "\n")
                     "\nmouse-1: next session, mouse-3: dashboard"))))
    (force-mode-line-update t)))

;;;; Global mode

(defvar agent-shell-deck-display-action-functions nil
  "Abnormal hook choosing how agent-shell-deck displays a session.
Each function is called with the shell buffer to show, or nil when the
buffer is not known yet (a session being started or restarted, whose
display may come later), and returns a `display-buffer' action or nil.
The first non-nil action is used; if none, agent-shell's own
`agent-shell-display-action' applies.")

(defun agent-shell-deck--display-action (&optional buffer)
  "Return the `display-buffer' action for showing session BUFFER, or nil.
BUFFER is nil when the session is not known yet."
  (run-hook-with-args-until-success 'agent-shell-deck-display-action-functions buffer))

(defun agent-shell-deck--routed-p (action)
  "Return non-nil if display ACTION sends the session to another tab."
  (alist-get 'agent-shell-deck-tab (cdr action)))

(defun agent-shell-deck--display-other-window (buffer &optional route)
  "Display session BUFFER in a window other than the selected one; return it.
What is displayed is the shell or its viewport, as
`agent-shell-deck-compat-view-buffer' chooses.  Uses the action from
`agent-shell-deck-display-action-functions', if any, with
`inhibit-same-window' added.  With ROUTE, the action may send BUFFER to
another tab (see `agent-shell-deck--show'); without, it stays in this
one, for callers that keep the selected window."
  (let* ((action (or (agent-shell-deck--display-action (and route buffer)) '(nil)))
         (action (cons (car action) (cons '(inhibit-same-window . t) (cdr action))))
         (view (agent-shell-deck-compat-view-buffer buffer)))
    (if (agent-shell-deck--routed-p action)
        (let ((display-buffer-overriding-action action))
          (display-buffer view))
      (display-buffer view action))))

;;;###autoload
(define-minor-mode agent-shell-deck-mode
  "Track agent-shell sessions for agent-shell-deck.
Subscribes to the events of every agent shell, records which sessions
need attention, and keeps the dashboard and mode-line indicator
current.  The dashboard enables this mode when opened."
  :global t
  :group 'agent-shell-deck
  (if agent-shell-deck-mode
      (progn
        (agent-shell-deck-compat-add-shell-hook #'agent-shell-deck--track)
        (mapc #'agent-shell-deck--track (agent-shell-deck-compat-buffers))
        (add-hook 'window-buffer-change-functions
                  #'agent-shell-deck--acknowledge-selected)
        (add-hook 'window-selection-change-functions
                  #'agent-shell-deck--acknowledge-selected)
        (add-function :after after-focus-change-function
                      #'agent-shell-deck--acknowledge-selected)
        (agent-shell-deck--place-mode-line))
    (agent-shell-deck-compat-remove-shell-hook #'agent-shell-deck--track)
    (mapc #'agent-shell-deck--untrack (agent-shell-deck-compat-buffers))
    (remove-hook 'window-buffer-change-functions
                 #'agent-shell-deck--acknowledge-selected)
    (remove-hook 'window-selection-change-functions
                 #'agent-shell-deck--acknowledge-selected)
    (remove-function after-focus-change-function
                     #'agent-shell-deck--acknowledge-selected)
    (agent-shell-deck--remove-mode-line)
    (when agent-shell-deck--update-timer
      (cancel-timer agent-shell-deck--update-timer)
      (setq agent-shell-deck--update-timer nil))
    (agent-shell-deck--desktop-close t)
    (setq agent-shell-deck--desktop-capabilities 'unknown)
    (setq agent-shell-deck--mode-line-string nil)
    (force-mode-line-update t)))

(defun agent-shell-deck--ensure-mode ()
  "Enable `agent-shell-deck-mode' if it is off."
  (unless agent-shell-deck-mode
    (agent-shell-deck-mode 1)))

;;;; Choosing a session

(defvar-local agent-shell-deck-session-at-point-function nil
  "Function returning the shell buffer at point, or nil.
Set by buffers that list sessions, such as the dashboard.")

(defun agent-shell-deck--session-at-point ()
  "Return the shell buffer at point in a session list, or nil."
  (when agent-shell-deck-session-at-point-function
    (let ((buffer (funcall agent-shell-deck-session-at-point-function)))
      (and (agent-shell-deck-compat-shell-p buffer) buffer))))

(defun agent-shell-deck--annotate (sessions)
  "Return a completion annotation function for SESSIONS."
  (lambda (name)
    (when-let* ((session (seq-find (lambda (s) (equal (agent-shell-deck-session-name s) name))
                                   sessions)))
      (concat "  "
              (agent-shell-deck-state-label (agent-shell-deck-session-state session))
              "  "
              (or (agent-shell-deck-location-name (agent-shell-deck-session-location session))
                  (abbreviate-file-name (agent-shell-deck-session-directory session)))
              (when-let* ((title (agent-shell-deck--first-line
                                  (agent-shell-deck-session-title session))))
                (concat "  " (propertize title 'face 'completions-annotations)))))))

(defun agent-shell-deck-read-session (prompt &optional predicate)
  "Read a session with PROMPT and return its shell buffer.
Only sessions satisfying PREDICATE, a function of an
`agent-shell-deck-session', are offered.  Sessions are ordered by
urgency."
  (let* ((sessions (agent-shell-deck-sort-sessions
                    (seq-filter (or predicate #'always) (agent-shell-deck-sessions))))
         (names (mapcar #'agent-shell-deck-session-name sessions)))
    (unless sessions
      (user-error "No matching agent-shell sessions"))
    (let ((name (completing-read
                 prompt
                 (lambda (string pred action)
                   (if (eq action 'metadata)
                       `(metadata (category . buffer)
                                  (display-sort-function . identity)
                                  (annotation-function . ,(agent-shell-deck--annotate sessions)))
                     (complete-with-action action names string pred)))
                 nil t nil nil (car names))))
      (or (get-buffer name)
          (user-error "No agent-shell session named %S" name)))))

(defun agent-shell-deck--session-dwim (prompt)
  "Return the session to act on: at point, the current shell, or read one.
PROMPT is used when reading.  In a session list, only the session at
point is used."
  (cond (agent-shell-deck-session-at-point-function
         (or (agent-shell-deck--session-at-point)
             (user-error "No session on this line")))
        ((agent-shell-deck-compat-shell-for-buffer (current-buffer)))
        (t (agent-shell-deck-read-session prompt))))

(defvar-local agent-shell-deck-project-at-point-function nil
  "Function returning the project root at point when no session is, or nil.
Set by buffers that list sessions, for their project headings.")

(defvar-local agent-shell-deck-targets-function nil
  "Function returning the shell buffers a command for several sessions acts on.
Set by buffers that list sessions, such as the dashboard.  It returns a
list, empty if there is nothing to act on.")

(defun agent-shell-deck--targets (prompt)
  "Return the sessions to act on, as a list of shell buffers.
In a session list, those its `agent-shell-deck-targets-function'
returns; elsewhere the current shell, or one read with PROMPT."
  (if agent-shell-deck-targets-function
      (or (seq-filter #'agent-shell-deck-compat-shell-p
                      (funcall agent-shell-deck-targets-function))
          (user-error "No session on this line"))
    (list (or (agent-shell-deck-compat-shell-for-buffer (current-buffer))
              (agent-shell-deck-read-session prompt)))))

(defun agent-shell-deck--busy-p (buffer)
  "Return non-nil if the agent of shell BUFFER is in the middle of a turn."
  (memq (agent-shell-deck--status buffer) '(working permission input)))

(defun agent-shell-deck--describe (buffers)
  "Return BUFFERS for a prompt: one name, or the count and the names."
  (if (cdr buffers)
      (format "%d agent sessions (%s)" (length buffers)
              (mapconcat #'buffer-name buffers ", "))
    (concat "agent session " (buffer-name (car buffers)))))

(defun agent-shell-deck--default-directory ()
  "Return a default directory for starting a session.
The project of the session at point, else the project of the heading at
point, else the current project root, else `default-directory'."
  (or (when-let* ((buffer (agent-shell-deck--session-at-point)))
        (let ((session (agent-shell-deck-session buffer)))
          (or (agent-shell-deck-location-worktree
               (agent-shell-deck-session-location session))
              (agent-shell-deck-location-root
               (agent-shell-deck-session-location session))
              (agent-shell-deck-session-directory session))))
      (and agent-shell-deck-project-at-point-function
           (funcall agent-shell-deck-project-at-point-function))
      (when-let* ((project (project-current)))
        (project-root project))
      default-directory))

(defun agent-shell-deck--read-directory (prompt)
  "Read a directory to start an agent in, asking with PROMPT.
Offer the known projects through `project-prompter', defaulting to the
project of `agent-shell-deck--default-directory'; the prompter also
reads any other directory, starting from that one."
  (let ((default-directory (file-name-as-directory
                            (expand-file-name (agent-shell-deck--default-directory)))))
    (funcall project-prompter prompt)))

;;;; Commands

(defun agent-shell-deck--show (buffer)
  "Display shell BUFFER as configured and select its window.
What is displayed is the shell or its viewport, as
`agent-shell-deck-compat-view-buffer' chooses; the action is chosen
for the shell, whose directory names its project.  An action sending
BUFFER to its project's tab overrides the user's `display-buffer-alist',
which would otherwise keep it in this tab."
  (let ((action (agent-shell-deck--display-action buffer))
        (view (agent-shell-deck-compat-view-buffer buffer)))
    (if (agent-shell-deck--routed-p action)
        (let ((display-buffer-overriding-action action))
          (agent-shell-deck-compat-display view))
      (agent-shell-deck-compat-display view action))))

;;;###autoload
(defun agent-shell-deck-visit (buffer)
  "Display the agent session in BUFFER and select it.
Interactively, use the session at point in a session list, or read one."
  (interactive (list (if agent-shell-deck-session-at-point-function
                         (agent-shell-deck--session-dwim "Visit session: ")
                       (agent-shell-deck-read-session "Visit session: "))))
  (agent-shell-deck--show buffer))

(defun agent-shell-deck--start (directory config resume)
  "Start an agent with CONFIG in DIRECTORY; RESUME as in compat start.
Return the new shell buffer."
  (agent-shell-deck--ensure-mode)
  (let ((display-buffer-overriding-action
         (or (agent-shell-deck--display-action) display-buffer-overriding-action)))
    (agent-shell-deck-compat-start :directory directory :config config
                                   :resume resume)))

;;;###autoload
(defun agent-shell-deck-new (directory config)
  "Start a new agent session with CONFIG in DIRECTORY.
Interactively, read the directory among the known projects (defaulting
to the project of the session at point or of the current buffer) and
the agent."
  (interactive
   (list (agent-shell-deck--read-directory "Start agent in")
         (agent-shell-deck-compat-select-config "Agent: ")))
  (agent-shell-deck--start directory config nil))

;;;###autoload
(defun agent-shell-deck-resume (directory config)
  "Start an agent with CONFIG in DIRECTORY, offering earlier sessions.
The agent lists its saved sessions for DIRECTORY and asks which one to
resume, if it supports that; otherwise a new session starts."
  (interactive
   (list (agent-shell-deck--read-directory "Resume agent session in")
         (agent-shell-deck-compat-select-config "Agent: ")))
  (agent-shell-deck--start directory config t))

(defun agent-shell-deck-reload (buffers &optional fresh)
  "Restart the agents of sessions BUFFERS, continuing their conversations.
With FRESH (interactively, a prefix argument), start new conversations
with the same agents and directories instead.  Use this on sessions
whose agent exited or failed.  Interactively, act on the sessions
`agent-shell-deck--targets' chooses.

A session without a conversation to continue, or every session with
FRESH, loses its conversation; that is confirmed once, naming them.

One session is restarted as agent-shell does it, asking if its agent
is working.  Of several, working ones are skipped (interrupt them
first), one refusal does not stop the others, the restarted shells are
shown outside the selected window, and a summary names the sessions
not restarted."
  (interactive (list (agent-shell-deck--targets "Restart session: ")
                     current-prefix-arg))
  (let* ((several (cdr buffers))
         (skipped (when several
                    (mapcar (lambda (b) (cons b "working"))
                            (seq-filter #'agent-shell-deck--busy-p buffers))))
         (ids (mapcar (lambda (buffer)
                        (cons buffer (unless fresh (agent-shell-deck-compat-session-id buffer))))
                      (seq-remove (lambda (b) (assq b skipped)) buffers)))
         (discarded (mapcar #'car (seq-remove #'cdr ids)))
         (names (mapcar (lambda (buffer) (cons buffer (buffer-name buffer))) buffers)))
    (when (and discarded
               (not (y-or-n-p (format "Discard the conversation%s in %s and start anew? "
                                      (if (cdr discarded) "s" "")
                                      (mapconcat #'buffer-name discarded ", ")))))
      (user-error "Cancelled"))
    ;; Sessions killed while the question was open are gone.
    (dolist (entry ids)
      (unless (buffer-live-p (car entry))
        (push (cons (alist-get (car entry) names) "killed") skipped)))
    (setq ids (seq-filter (lambda (entry) (buffer-live-p (car entry))) ids))
    (if (not several)
        (when ids
          (let ((display-buffer-overriding-action
                 (or (agent-shell-deck--display-action) display-buffer-overriding-action)))
            (agent-shell-deck-compat-restart (caar ids) (cdar ids))))
      (let ((action (or (agent-shell-deck--display-action) '(nil)))
            (restarted 0))
        (let ((display-buffer-overriding-action
               (cons (car action) (cons '(inhibit-same-window . t) (cdr action)))))
          (pcase-dolist (`(,buffer . ,id) ids)
            (let ((name (buffer-name buffer)))
              ;; agent-shell selects each restarted shell; restore the
              ;; selection after each, so the next is not shown over it.
              (save-selected-window
                (condition-case err
                    (progn (agent-shell-deck-compat-restart buffer id)
                           (cl-incf restarted))
                  (error (push (cons name (error-message-string err)) skipped)))))))
        (message "Restarted %d of %d sessions%s" restarted (length buffers)
                 (if skipped
                     (concat "; not restarted: "
                             (mapconcat (pcase-lambda (`(,b . ,why))
                                          (format "%s: %s"
                                                  (if (bufferp b) (buffer-name b) b) why))
                                        (reverse skipped) ", "))
                   ""))))))

(defun agent-shell-deck-rename (buffer name)
  "Rename session BUFFER to NAME."
  (interactive
   (let ((buffer (agent-shell-deck--session-dwim "Rename session: ")))
     (list buffer (read-string "New name: " (buffer-name buffer)))))
  (let ((name (string-trim name)))
    (when (string-empty-p name)
      (user-error "Session name must not be empty"))
    (agent-shell-deck-compat-rename buffer name)
    (agent-shell-deck--schedule-update)))

(defun agent-shell-deck-interrupt (buffers)
  "Interrupt the agents of sessions BUFFERS that are working.
Pending permission requests and questions are cancelled.  For one
agent, whether to confirm is up to `agent-shell-confirm-interrupt';
for several, they are confirmed together.  Interactively, act on the
sessions `agent-shell-deck--targets' chooses."
  (interactive (list (agent-shell-deck--targets "Interrupt session: ")))
  (let ((working (seq-filter #'agent-shell-deck--busy-p buffers)))
    (cond
     ((null working)
      (user-error "No agent is working in %s"
                  (mapconcat #'buffer-name buffers ", ")))
     ((null (cdr working))
      (agent-shell-deck-compat-interrupt (car working)))
     ((y-or-n-p (format "Interrupt %d agents (%s)? " (length working)
                        (mapconcat #'buffer-name working ", ")))
      ;; Sessions killed while the question was open are gone.
      (dolist (buffer (seq-filter #'buffer-live-p working))
        (agent-shell-deck-compat-interrupt buffer t))))))

(defun agent-shell-deck-kill (buffers)
  "Kill sessions BUFFERS after one confirmation, shutting down their agents.
The transcripts stay on disk; agents that support it can resume the
conversations with `agent-shell-deck-resume'.  agent-shell still asks,
per session, before discarding prompts queued in it.  Interactively,
act on the sessions `agent-shell-deck--targets' chooses."
  (interactive (list (agent-shell-deck--targets "Kill session: ")))
  (let ((working (seq-count #'agent-shell-deck--busy-p buffers)))
    (when (y-or-n-p (format "Kill %s%s? "
                            (agent-shell-deck--describe buffers)
                            (cond ((zerop working) "")
                                  ((cdr buffers) (format " (%d working)" working))
                                  (t " (agent is working)"))))
      (mapc #'kill-buffer buffers))))

(defun agent-shell-deck-acknowledge (buffers)
  "Mark sessions BUFFERS as reviewed, clearing their unread or failed marks.
Sessions waiting on a permission decision or a question cannot be
acknowledged; answer or interrupt them instead.  Interactively, act on
the sessions `agent-shell-deck--targets' chooses."
  (interactive (list (agent-shell-deck--targets "Acknowledge session: ")))
  (agent-shell-deck--ensure-mode)
  (let ((count (seq-count #'agent-shell-deck--acknowledge buffers)))
    (cond ((cdr buffers)
           (message "Acknowledged %d session%s" count (if (= count 1) "" "s")))
          ((zerop count)
           (message "%s has nothing to acknowledge" (buffer-name (car buffers)))))))

(defun agent-shell-deck-acknowledge-all ()
  "Clear the unread and failed marks of every session."
  (interactive)
  (let ((count (seq-count #'agent-shell-deck--acknowledge
                          (agent-shell-deck-compat-buffers))))
    (message "Acknowledged %d session%s" count (if (= count 1) "" "s"))))

;;;; Sending prompts

(defvar agent-shell-deck-send-history nil
  "Prompts sent with `agent-shell-deck-send'.")

(defconst agent-shell-deck--send-outcomes
  '((sent "sent to" "session")
    (queued "queued for" "session")
    (steered "steered into" "turn")
    (handed "handed mid-turn to" "session"))
  "How `agent-shell-deck-send' reports each outcome: verb and noun.")

(defun agent-shell-deck--send-report (several outcomes skipped)
  "Return the outcome of sending as one line.
SEVERAL is non-nil if there were several targets.  OUTCOMES is a list of
\(BUFFER . OUTCOME), SKIPPED of (NAME . REASON)."
  (let* ((parts
          (append
           (seq-keep
            (pcase-lambda (`(,outcome ,verb ,noun))
              (when-let* ((buffers (mapcar #'car (seq-filter (lambda (o) (eq (cdr o) outcome))
                                                             outcomes))))
                (if several
                    (format "%s %d %s%s" verb (length buffers) noun
                            (if (cdr buffers) "s" ""))
                  (format "%s %s" verb (buffer-name (car buffers))))))
            agent-shell-deck--send-outcomes)
           (when skipped
             (list (format "skipped %d: %s" (length skipped)
                           (mapconcat (pcase-lambda (`(,name . ,why)) (format "%s: %s" name why))
                                      skipped ", "))))))
         (report (string-join (if outcomes parts (cons "nothing sent" parts)) "; ")))
    (concat (upcase (substring report 0 1)) (substring report 1))))

(defun agent-shell-deck-send (buffers prompt)
  "Send PROMPT to the agents of sessions BUFFERS, without showing them.
An agent in a turn gets PROMPT as `agent-shell-busy-submit-default-function'
decides, by default queued until the turn ends.  Sessions are skipped
if their agent exited or has no session (starting, or failed to start),
or if they are idle with input typed but not sent at their prompt,
which agent-shell would send along.  Sending to several sessions is
confirmed first.  A summary names the sessions skipped and why.

Interactively, act on the sessions `agent-shell-deck--targets' chooses
and read PROMPT in the minibuffer."
  (interactive
   (let ((buffers (agent-shell-deck--targets "Send to session: ")))
     (list buffers
           (read-string (format "Send to %s: "
                                (if (cdr buffers)
                                    (format "%d sessions" (length buffers))
                                  (buffer-name (car buffers))))
                        nil 'agent-shell-deck-send-history))))
  (when (string-blank-p prompt)
    (user-error "No prompt given"))
  ;; Named now: a session killed while confirming has no name after.
  (let ((names (mapcar (lambda (b) (cons b (buffer-name b))) buffers))
        outcomes skipped)
    (when (and (cdr buffers)
               (not (y-or-n-p (format "Send to %s? " (agent-shell-deck--describe buffers)))))
      (user-error "Cancelled"))
    (dolist (buffer buffers)
      (let ((name (alist-get buffer names)))
        (cond
         ((not (buffer-live-p buffer))
          (push (cons name "Session killed") skipped))
         ((eq (agent-shell-deck--status buffer) 'exited)
          (push (cons name "Agent exited") skipped))
         (t
          (condition-case err
              (push (cons buffer (agent-shell-deck-compat-send buffer prompt)) outcomes)
            (error (push (cons name (error-message-string err)) skipped)))))))
    (message "%s" (agent-shell-deck--send-report
                   (cdr buffers) (nreverse outcomes) (nreverse skipped)))))

(defvar agent-shell-deck--next-order nil
  "The sessions needing attention when `agent-shell-deck-next' last ran.")

;;;###autoload
(defun agent-shell-deck-next ()
  "Visit the next session that needs attention.
Sessions are visited in order of urgency, then waiting time; repeating
the command cycles through them."
  (interactive)
  (agent-shell-deck--ensure-mode)
  (let* ((waiting (agent-shell-deck-sort-sessions
                   (seq-filter #'agent-shell-deck-session-attention-p
                               (agent-shell-deck-sessions))))
         (buffers (mapcar #'agent-shell-deck-session-buffer waiting))
         (current (agent-shell-deck-compat-shell-for-buffer (window-buffer)))
         (next (or (if (memq current buffers)
                       (cadr (memq current buffers))
                     ;; Visiting acknowledged CURRENT, so it left the
                     ;; list: go on from where it was.
                     (seq-find (lambda (buffer) (memq buffer buffers))
                               (cdr (memq current agent-shell-deck--next-order))))
                   (car buffers))))
    (setq agent-shell-deck--next-order buffers)
    (if next
        (agent-shell-deck--show next)
      (message "No agent session needs attention"))))

(declare-function agent-shell-deck "agent-shell-deck-dashboard")
(declare-function agent-shell-deck-workspace "agent-shell-deck-workspace")
(declare-function agent-shell-deck-workspace-project "agent-shell-deck-workspace")
(declare-function agent-shell-deck-workspace-close "agent-shell-deck-workspace")
(declare-function agent-shell-deck-workspace-tile "agent-shell-deck-workspace")
(declare-function agent-shell-deck-workspace-add "agent-shell-deck-workspace")
(declare-function agent-shell-deck-workspace-toggle-sidebar "agent-shell-deck-workspace")
(declare-function agent-shell-deck-worktree-new "agent-shell-deck-worktree")

;;;###autoload (autoload 'agent-shell-deck-command-map "agent-shell-deck" nil t 'keymap)
(defvar-keymap agent-shell-deck-command-map
  :doc "Prefix keymap for agent-shell-deck commands.
Bind it to a key of your choice, for example:

  (keymap-global-set \"C-c d\" \\='agent-shell-deck-command-map)"
  :prefix 'agent-shell-deck-command-map
  "d" #'agent-shell-deck
  "w" #'agent-shell-deck-workspace
  "n" #'agent-shell-deck-new
  "r" #'agent-shell-deck-resume
  "j" #'agent-shell-deck-next
  "v" #'agent-shell-deck-visit
  "t" #'agent-shell-deck-worktree-new
  "p" #'agent-shell-deck-workspace-project
  "q" #'agent-shell-deck-workspace-close
  "T" #'agent-shell-deck-workspace-tile
  "+" #'agent-shell-deck-workspace-add
  "TAB" #'agent-shell-deck-workspace-toggle-sidebar)

(provide 'agent-shell-deck)
;;; agent-shell-deck.el ends here
