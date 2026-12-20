;;; agent-shell-deck-compat.el --- agent-shell integration boundary -*- lexical-binding: t; -*-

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

;; Every call into `agent-shell' made by agent-shell-deck goes through
;; this file.  The rest of the package never touches agent-shell symbols,
;; so an upstream change is absorbed here.
;;
;; Private upstream definitions are used in exactly ten places, each
;; marked "PRIVATE" below and explained in docs/architecture.md:
;;
;; - `agent-shell--state' as the argument `agent-shell-get-model-name'
;;   requires;
;; - the session title stored in that state;
;; - the agent process stored in that state's ACP client;
;; - `agent-shell-viewport--shell-buffer', to map a viewport to its shell;
;; - `agent-shell--version', for the load-time version check;
;; - `agent-shell--prompt-input', to see unsent input before sending;
;; - `agent-shell-viewport--buffer', to find or create a shell's viewport;
;; - `agent-shell--start' and `agent-shell--display-viewport-when-ready',
;;   to start a shell showing its viewport;
;; - `agent-shell--auto-preferred-config', to start the preferred agent
;;   without the picker.
;;
;; Those uses fail soft: a structural change upstream yields nil, which
;; the UI shows as an empty column or an unacknowledged session, rather
;; than an error, and without the viewport functions a session is shown
;; through its shell.  The viewport functions are only checked to exist,
;; though: a changed signature shows as an error when displaying a
;; session.  The unsent-input check fails closed: without it, nothing is
;; sent.
;;
;; Two event payloads are read beyond what upstream documents, for the
;; text of notifications: the tool call of a permission request and the
;; question of an elicitation request.  Those readers fail soft too.

;;; Code:

(require 'agent-shell)
(require 'cl-lib)
(require 'map)
(require 'seq)

;; MELPA versions agent-shell by date, which satisfies any version in
;; Package-Requires, so compare upstream's own version string.  PRIVATE:
;; `agent-shell--version' is the only place the real version is recorded;
;; it is read once, here, and only to warn.
(defconst agent-shell-deck-compat-minimum-version "0.96.1"
  "Oldest agent-shell version agent-shell-deck is tested with.")

(defun agent-shell-deck-compat-check-version ()
  "Warn if the loaded agent-shell is older than the supported minimum.
Return non-nil if it is recent enough."
  (let ((version (bound-and-true-p agent-shell--version)))
    (or (and (stringp version)
             (version<= agent-shell-deck-compat-minimum-version version))
        (progn
          (display-warning
           'agent-shell-deck
           (format "agent-shell-deck needs agent-shell %s or newer, but %s is \
loaded.  Upgrade it (M-x package-upgrade RET agent-shell RET) and restart Emacs."
                   agent-shell-deck-compat-minimum-version
                   (or version "an unknown version"))
           :error)
          nil))))

(agent-shell-deck-compat-check-version)

(defun agent-shell-deck-compat-buffers ()
  "Return the live agent shell buffers, most recently used first."
  (seq-filter #'buffer-live-p (agent-shell-buffers)))

(defun agent-shell-deck-compat-shell-p (buffer)
  "Return non-nil if BUFFER is a live agent shell buffer."
  (and (buffer-live-p buffer)
       (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                'agent-shell-mode)))

(defun agent-shell-deck-compat-shell-for-buffer (buffer)
  "Return the agent shell buffer that BUFFER shows, or nil.
BUFFER may be a shell buffer or one of its viewport buffers."
  (cond
   ((agent-shell-deck-compat-shell-p buffer) buffer)
   ((and (buffer-live-p buffer)
         (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                  '(agent-shell-viewport-view-mode
                                    agent-shell-viewport-edit-mode)))
    ;; PRIVATE: the public `agent-shell-shell-buffer' falls back to a
    ;; shell of the current project when the viewport has none, which can
    ;; call the user's `agent-shell-cwd-function' and pick the wrong
    ;; shell.  This runs from window change hooks, so use the exact
    ;; derivation without fallback.
    (let ((shell (and (fboundp 'agent-shell-viewport--shell-buffer)
                      (ignore-errors (agent-shell-viewport--shell-buffer buffer)))))
      (and (agent-shell-deck-compat-shell-p shell) shell)))))

(defun agent-shell-deck-compat-status (buffer)
  "Return the upstream status of shell BUFFER.
The value is `busy', `blocked' or `ready', or nil if it cannot be read."
  (ignore-errors (agent-shell-status :shell-buffer buffer)))

(defun agent-shell-deck-compat-session-id (buffer)
  "Return the ACP session id of shell BUFFER, or nil before one exists."
  (ignore-errors (agent-shell-session-id :shell-buffer buffer)))

(defun agent-shell-deck-compat-initialized-p (buffer)
  "Return non-nil once shell BUFFER has finished initializing.
That covers the ACP handshake, authentication and session setup."
  (ignore-errors (agent-shell-initialized-p :shell-buffer buffer)))

(defun agent-shell-deck-compat--state (buffer)
  "Return the private state alist of shell BUFFER, or nil.
PRIVATE: `agent-shell--state' is internal to agent-shell."
  (let ((state (buffer-local-value 'agent-shell--state buffer)))
    (and (listp state) state)))

(defun agent-shell-deck-compat-title (buffer)
  "Return the session title of shell BUFFER, or nil.
PRIVATE: no public accessor exists; `session-title-changed' events only
report later changes."
  (ignore-errors
    (let ((title (map-nested-elt (agent-shell-deck-compat--state buffer)
                                 '(:session :title))))
      (and (stringp title) (not (string-empty-p title)) title))))

(defun agent-shell-deck-compat-model (buffer)
  "Return the current model name of shell BUFFER, or nil.
PRIVATE: `agent-shell-get-model-name' is public but takes the internal
state alist as its argument."
  (ignore-errors
    (when-let* ((state (agent-shell-deck-compat--state buffer))
                (name (with-current-buffer buffer
                        (agent-shell-get-model-name state))))
      (and (stringp name) (not (string-empty-p name)) name))))

(defun agent-shell-deck-compat-agent-name (buffer)
  "Return the display name of the agent behind shell BUFFER, or nil."
  (ignore-errors
    (when-let* ((config (agent-shell-get-config buffer)))
      (or (map-elt config :mode-line-name)
          (map-elt config :buffer-name)
          (when-let* ((id (map-elt config :identifier)))
            (format "%s" id))))))

(defun agent-shell-deck-compat-process (buffer)
  "Return the agent process of shell BUFFER, or nil if none was started.
PRIVATE: the ACP client and its process are internal to agent-shell and
acp.el, and no event reports the process exiting while the agent is
idle."
  (ignore-errors
    (let ((process (map-nested-elt (agent-shell-deck-compat--state buffer)
                                   '(:client :process))))
      (and (processp process) process))))

(defun agent-shell-deck-compat-watch-process (buffer function)
  "Call FUNCTION with BUFFER once the agent process of BUFFER ends.
Return non-nil if a process was found and is now watched.  Watching the
same process again is a no-op.  The process sentinel installed by acp.el
keeps running first; FUNCTION is added after it with `add-function', on
that process object only."
  (when-let* ((process (agent-shell-deck-compat-process buffer)))
    (unless (process-get process 'agent-shell-deck-watched)
      (process-put process 'agent-shell-deck-watched t)
      (add-function :after (process-sentinel process)
                    (lambda (proc _event)
                      (unless (process-live-p proc)
                        (funcall function buffer)))))
    t))

(defconst agent-shell-deck-compat-events
  '(init-finished prompt-ready session-selected input-submitted turn-complete
    permission-request permission-response elicitation-request
    elicitation-response error session-title-changed config-option-update
    clean-up)
  "Upstream events that can change what agent-shell-deck displays.
Other events, notably the per-chunk streaming ones, are dropped before
they reach the rest of the package.")

;; The event payloads below are documented as keys of the event data,
;; but not their structure (the tool call), or not at all (elicitation
;; events are missing from the `agent-shell-subscribe-to' docstring).
;; Both readers return nil when the structure differs.

(defun agent-shell-deck-compat--string (value)
  "Return VALUE if it is a non-empty string, else nil."
  (and (stringp value) (not (string-empty-p value)) value))

(defun agent-shell-deck-compat-tool-call (data)
  "Return the tool call of `permission-request' event DATA as (TITLE . KIND).
Each is a string or nil.  UNDOCUMENTED: the event's :tool-call is
documented, its keys are not."
  (let ((tool-call (ignore-errors (map-elt data :tool-call))))
    (cons (agent-shell-deck-compat--string (ignore-errors (map-elt tool-call :title)))
          (agent-shell-deck-compat--string (ignore-errors (map-elt tool-call :kind))))))

(defun agent-shell-deck-compat-question (data)
  "Return the question of `elicitation-request' event DATA, or nil.
UNDOCUMENTED: the event and its :message are not documented."
  (agent-shell-deck-compat--string (ignore-errors (map-elt data :message))))

(defun agent-shell-deck-compat-idle-timeout (event)
  "Return the seconds agent-shell waits before reporting EVENT as idle.
EVENT is an event symbol such as `permission-request'; the value comes
from `agent-shell-idle-timeout'."
  (agent-shell-idle-timeout :event event))

(defun agent-shell-deck-compat-subscribe (buffer function)
  "Subscribe FUNCTION to the events of shell BUFFER; return a token.
FUNCTION is called with BUFFER, the event symbol, and the event's data
alist, for events in `agent-shell-deck-compat-events' only."
  (agent-shell-subscribe-to
   :shell-buffer buffer
   :on-event (lambda (event)
               (let ((type (map-elt event :event)))
                 (when (memq type agent-shell-deck-compat-events)
                   (funcall function buffer type (map-elt event :data)))))))

(defun agent-shell-deck-compat-unsubscribe (buffer token)
  "Remove the subscription TOKEN from shell BUFFER, if still possible."
  (when (agent-shell-deck-compat-shell-p buffer)
    (with-current-buffer buffer
      (ignore-errors (agent-shell-unsubscribe :subscription token)))))

(defun agent-shell-deck-compat-add-shell-hook (function)
  "Call FUNCTION in every agent shell buffer created from now on."
  (add-hook 'agent-shell-mode-hook function))

(defun agent-shell-deck-compat-remove-shell-hook (function)
  "Stop calling FUNCTION for new agent shell buffers."
  (remove-hook 'agent-shell-mode-hook function))

(defun agent-shell-deck-compat-interrupt (buffer &optional no-confirm)
  "Interrupt the agent of shell BUFFER, asking first as agent-shell does.
With NO-CONFIRM, do not ask: the caller has."
  (with-current-buffer buffer
    (let ((agent-shell-confirm-interrupt
           (and (not no-confirm) agent-shell-confirm-interrupt)))
      (agent-shell-interrupt))))

(defun agent-shell-deck-compat-restart (buffer &optional session-id)
  "Restart shell BUFFER, resuming SESSION-ID if non-nil.
The old buffer is killed and a new one started with the same agent and
directory; agent-shell asks first if the agent is busy."
  (with-current-buffer buffer
    ;; `agent-shell-restart' kills the shell before starting the new one,
    ;; which then takes `agent-shell-cwd-function' or the project root
    ;; instead of the shell's directory.
    (let* ((directory default-directory)
           (agent-shell-cwd-function (lambda () directory)))
      (agent-shell-restart :session-id session-id))))

(defun agent-shell-deck-compat-rename (buffer name)
  "Rename shell BUFFER to NAME, uniquified if taken.
Goes through shell-maker so the shell keeps the name across restarts.
A viewport of BUFFER is renamed along: agent-shell finds it by name."
  (let ((old-name (buffer-name buffer))
        (viewport (agent-shell-deck-compat-viewport buffer)))
    (shell-maker-set-buffer-name buffer name)
    (when viewport
      (with-current-buffer viewport
        (rename-buffer (concat (buffer-name buffer)
                               (string-remove-prefix old-name (buffer-name viewport)))
                       t)))))

(defun agent-shell-deck-compat-draft (buffer)
  "Return the text typed but not submitted at the prompt of shell BUFFER.
Return nil if there is none, and `unknown' if it cannot be read.
PRIVATE: no public accessor exists, and `agent-shell-insert' submits
that text together with what it inserts."
  (if (fboundp 'agent-shell--prompt-input)
      (condition-case nil
          (with-current-buffer buffer
            (agent-shell--prompt-input))
        (error 'unknown))
    'unknown))

(defun agent-shell-deck-compat-send (buffer text)
  "Send TEXT as a prompt to shell BUFFER without displaying it.
If the agent is in a turn, TEXT goes to
`agent-shell-busy-submit-default-function', which leaves the prompt
alone; return `queued', `steered', or `handed' for a function other than
agent-shell's two.  Otherwise submit TEXT now and return `sent'.

Signal a `user-error' giving the reason when TEXT cannot be sent safely:
the agent has no session yet (agent-shell would hold TEXT and later
submit it after anything typed meanwhile), or input is typed but not
sent at the prompt (agent-shell would submit it along), or that cannot
be checked.  The check and the submission run without yielding."
  (with-current-buffer buffer
    (if (shell-maker-busy)
        (let ((function agent-shell-busy-submit-default-function)
              (steering (agent-shell-steering-supported-p)))
          (funcall function text)
          (pcase function
            ('agent-shell-busy-submit-queue 'queued)
            ('agent-shell-busy-submit-steer (if steering 'steered 'queued))
            (_ 'handed)))
      (unless (agent-shell-session-id :shell-buffer buffer)
        (user-error "No agent session yet (starting, or it failed to start)"))
      (pcase (agent-shell-deck-compat-draft buffer)
        ('unknown (user-error "Cannot check for unsent input (agent-shell changed)"))
        ('nil (agent-shell-insert :text text :submit t :no-focus t :shell-buffer buffer)
              'sent)
        (_ (user-error "Unsent input at its prompt"))))))

(defun agent-shell-deck-compat-select-config (prompt)
  "Return the agent configuration to start, reading it with PROMPT.
As agent-shell does, an `agent-shell-preferred-agent-config' set to an
agent, not just to preselect one, is used without asking."
  ;; PRIVATE: `agent-shell-select-config' only preselects the preferred
  ;; agent; agent-shell's own commands consult this first.
  (or (and (fboundp 'agent-shell--auto-preferred-config)
           (agent-shell--auto-preferred-config))
      (agent-shell-select-config :prompt prompt)
      (user-error "No agent configuration selected")))

(defun agent-shell-deck-compat-viewport (buffer &optional create)
  "Return the viewport buffer of shell BUFFER, or nil if it has none.
With CREATE, create it if missing, as `agent-shell-toggle' does.
PRIVATE: agent-shell has no public accessor for a shell's viewport.
Without one, return nil."
  (when (fboundp 'agent-shell-viewport--buffer)
    (agent-shell-viewport--buffer :shell-buffer buffer :existing-only (not create))))

(defun agent-shell-deck-compat-view-buffer (buffer)
  "Return the buffer through which to show shell BUFFER.
With `agent-shell-prefer-viewport-interaction', that is its viewport,
created if missing; otherwise BUFFER itself."
  (or (and agent-shell-prefer-viewport-interaction
           (agent-shell-deck-compat-viewport buffer t))
      buffer))

(defun agent-shell-deck-compat-display (buffer &optional action)
  "Display BUFFER, a shell or its viewport, and select its window.
Use the display ACTION if non-nil, else `agent-shell-display-action',
as agent-shell itself does.  A window already showing BUFFER is reused."
  (select-window (or (get-buffer-window buffer)
                     (display-buffer buffer (or action agent-shell-display-action))
                     (user-error "Cannot display %s" (buffer-name buffer)))))

(cl-defun agent-shell-deck-compat-start (&key directory config resume)
  "Start an agent shell in DIRECTORY with agent CONFIG; return its buffer.
With RESUME non-nil, let the agent offer earlier sessions for DIRECTORY
to resume (agent-shell's `prompt' session strategy); otherwise always
start a new session.  The shell, or with
`agent-shell-prefer-viewport-interaction' its viewport, is displayed
through `agent-shell-display-action', or
`display-buffer-overriding-action' if the caller binds it; when
resuming, once a session is chosen."
  (unless (file-directory-p directory)
    (user-error "Cannot start agent: not a directory: %s" directory))
  (let* ((directory (file-name-as-directory (expand-file-name directory)))
         (default-directory directory)
         (agent-shell-cwd-function (lambda () directory))
         (agent-shell-session-strategy (if resume 'prompt 'new)))
    (if (and agent-shell-prefer-viewport-interaction
             (fboundp 'agent-shell--start)
             (fboundp 'agent-shell--display-viewport-when-ready))
        ;; PRIVATE: as agent-shell starts a new shell preferring the
        ;; viewport (`agent-shell--dwim'); `agent-shell-start' always
        ;; shows the shell.  An empty :append keeps the current buffer's
        ;; region or file out of the compose buffer.
        (let ((shell (agent-shell--start :config config :no-focus t :new-session t)))
          (agent-shell--display-viewport-when-ready :shell-buffer shell :append "")
          shell)
      (agent-shell-start :config config))))

(provide 'agent-shell-deck-compat)
;;; agent-shell-deck-compat.el ends here
