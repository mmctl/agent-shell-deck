;;; agent-shell-deck-integration-test.el --- Tests against real agent-shell -*- lexical-binding: t; -*-

;;; Commentary:

;; These tests run the installed agent-shell against test/mock-acp-agent.py,
;; so they exercise the real event stream, status API and the private
;; state reads in agent-shell-deck-compat.el.  They are skipped when
;; python3 is not available.

;;; Code:

(require 'ert)
(require 'agent-shell-deck)
(require 'agent-shell-deck-dashboard)

;; Keep shell-maker history and agent-shell state out of the user's
;; configuration directory.
(setq user-emacs-directory
      (file-name-as-directory (make-temp-file "deck-test-emacs-" t)))
(setq shell-maker-root-path user-emacs-directory)
;; Read once agent-shell is loaded, and deleted by restoring.
(setq agent-shell--saved-sessions-file
      (expand-file-name "agent-shell/sessions.eld" user-emacs-directory))

(defconst agent-shell-deck-test--mock-agent
  (expand-file-name "mock-acp-agent.py"
                    (file-name-directory (or load-file-name buffer-file-name)))
  "Path of the mock ACP agent.")

(defun agent-shell-deck-test--mock-config (&rest flags)
  "Return an agent-shell config running the mock agent with FLAGS."
  (agent-shell-make-agent-config
   :identifier 'mock
   :mode-line-name "Mock"
   :buffer-name "Mock"
   :shell-prompt "Mock> "
   :shell-prompt-regexp "Mock> "
   :client-maker (lambda (buffer)
                   (acp-make-client :command "python3"
                                    :command-params (cons agent-shell-deck-test--mock-agent flags)
                                    :context-buffer buffer))))

(defun agent-shell-deck-test--wait (predicate &optional timeout)
  "Process events until PREDICATE returns non-nil; fail after TIMEOUT seconds."
  (let ((deadline (+ (float-time) (or timeout 10))))
    (while (and (not (funcall predicate)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (should (funcall predicate))))

(defun agent-shell-deck-test--state (buffer)
  "Return the displayed state of shell BUFFER."
  (agent-shell-deck-session-state (agent-shell-deck-session buffer)))

(defun agent-shell-deck-test--submit (buffer text)
  "Submit TEXT as a prompt in shell BUFFER, then look elsewhere.
Submitting displays the shell; a shell being looked at is not marked."
  (agent-shell-insert :text text :submit t :shell-buffer buffer)
  (switch-to-buffer "*deck-test-other*"))

(defmacro agent-shell-deck-test--with-shell (var &rest body)
  "Start a mock agent shell bound to VAR, run BODY, then clean up."
  (declare (indent 1))
  `(progn
     (skip-unless (executable-find "python3"))
     (let* ((agent-shell-deck-notifiers nil)
            (agent-shell-confirm-interrupt nil)
            (agent-shell-inhibit-system-sleep nil)
            (shell-maker-prompt-before-killing-buffer nil)
            (agent-shell-show-welcome-message nil)
            (agent-shell-transcript-file-path-function nil)
            (directory (make-temp-file "deck-test-" t))
            (,var nil))
       (unwind-protect
           (progn
             (agent-shell-deck-mode 1)
             (setq ,var (agent-shell-deck-compat-start
                         :directory directory
                         :config (agent-shell-deck-test--mock-config)))
             ;; Viewing the shell would acknowledge it; look elsewhere.
             (switch-to-buffer (get-buffer-create "*deck-test-other*"))
             (agent-shell-deck-test--wait
              (lambda () (eq (agent-shell-deck-test--state ,var) 'ready)))
             ,@body)
         (when (buffer-live-p ,var)
           (let ((kill-buffer-query-functions nil))
             (kill-buffer ,var)))
         (agent-shell-deck-mode -1)
         (delete-directory directory t)))))

(defun agent-shell-deck-test--select-config (preference)
  "Return (CONFIG . PROMPTED) from selecting a config with PREFERENCE.
PREFERENCE is the value of `agent-shell-preferred-agent-config'; the
mock agent is the only configured one.  PROMPTED is non-nil if the
picker was shown, which answers with its default."
  (let* ((agent-shell-agent-configs (list (agent-shell-deck-test--mock-config)))
         (agent-shell-preferred-agent-config preference)
         ;; The picker would render icons into the user's cache.
         (agent-shell-show-config-icons nil)
         (prompted nil)
         (config (cl-letf (((symbol-function 'completing-read)
                            (lambda (_prompt _table &optional _pred _require _initial _hist def
                                             &rest _)
                              (setq prompted t)
                              (if (consp def) (car def) def))))
                   (agent-shell-deck-compat-select-config "Agent: "))))
    (cons config prompted)))

(ert-deftest agent-shell-deck-integration-preferred-config-skips-picker ()
  (pcase-dolist (preference '(mock (auto . mock)))
    (pcase-let ((`(,config . ,prompted) (agent-shell-deck-test--select-config preference)))
      (should (eq (map-elt config :identifier) 'mock))
      (should-not prompted))))

(ert-deftest agent-shell-deck-integration-preselected-config-prompts ()
  (pcase-let ((`(,config . ,prompted) (agent-shell-deck-test--select-config '(preselect . mock))))
    (should (eq (map-elt config :identifier) 'mock))
    (should prompted)))

(ert-deftest agent-shell-deck-integration-session-fields ()
  (agent-shell-deck-test--with-shell shell
    (let ((session (agent-shell-deck-session shell)))
      (should (equal (agent-shell-deck-session-agent session) "Mock"))
      (should (equal (agent-shell-deck-session-model session) "Mock Model"))
      (should (eq (agent-shell-deck-session-status session) 'ready))
      (should-not (agent-shell-deck-session-attention-p session))
      (should (memq shell (mapcar #'agent-shell-deck-session-buffer
                                  (agent-shell-deck-sessions)))))))

(ert-deftest agent-shell-deck-integration-turn-marks-unread ()
  (agent-shell-deck-test--with-shell shell
    (agent-shell-deck-test--submit shell "hello")
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'unread)))
    (should (equal (agent-shell-deck-compat-title shell) "hello"))
    (should (agent-shell-deck-session-attention-p (agent-shell-deck-session shell)))
    ;; Visiting the shell acknowledges it.
    ;; Batch frames never have input focus; pretend this one does.
    (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
      (switch-to-buffer shell)
      (run-hook-with-args 'window-buffer-change-functions (selected-frame)))
    (should (eq (agent-shell-deck-test--state shell) 'ready))))

(ert-deftest agent-shell-deck-integration-permission ()
  (agent-shell-deck-test--with-shell shell
    (let* ((notified nil)
           (agent-shell-deck-notifiers
            `((permission ,(lambda (buffer kind detail)
                             (push (list buffer kind detail) notified))))))
      (agent-shell-deck-test--submit shell "permission")
      (agent-shell-deck-test--wait
       (lambda () (eq (agent-shell-deck-test--state shell) 'permission)))
      ;; The tool call's title and kind come from upstream's event data.
      (should (equal notified `((,shell permission "touch file (execute)")))))
    (should (agent-shell-deck-session-attention-p (agent-shell-deck-session shell)))
    (agent-shell-deck-compat-interrupt shell)
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'ready)))))

(ert-deftest agent-shell-deck-integration-desktop-popup-lifetime ()
  ;; The popup must outlive the update that follows the request (upstream
  ;; reports `blocked' by then) and go once the request is cancelled.
  (skip-unless (require 'notifications nil t))
  (agent-shell-deck-test--with-shell shell
    (let ((shown nil)
          (closed nil)
          (agent-shell-deck--desktop-notifications nil)
          (agent-shell-deck--desktop-capabilities 'unknown)
          (agent-shell-deck-notifiers '((permission agent-shell-deck-notify-desktop))))
      (cl-letf (((symbol-function 'dbus-ping) (lambda (&rest _) t))
                ((symbol-function 'notifications-notify)
                 (lambda (&rest _) (push 7 shown) 7))
                ((symbol-function 'notifications-close-notification)
                 (lambda (id &rest _) (push id closed)))
                ((symbol-function 'notifications-get-capabilities) #'ignore))
        (agent-shell-deck-test--submit shell "permission")
        (agent-shell-deck-test--wait
         (lambda () (eq (agent-shell-deck-test--state shell) 'permission)))
        (agent-shell-deck--run-update)
        (should (equal shown '(7)))
        (should-not closed)
        (agent-shell-deck-compat-interrupt shell)
        (agent-shell-deck-test--wait
         (lambda () (eq (agent-shell-deck-test--state shell) 'ready)))
        (agent-shell-deck--run-update)
        (should (equal closed '(7)))))))

(ert-deftest agent-shell-deck-integration-interrupt-is-not-unread ()
  (agent-shell-deck-test--with-shell shell
    (agent-shell-deck-test--submit shell "slow")
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'working)))
    (agent-shell-deck-interrupt (list shell))
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'ready)))
    (should-not (agent-shell-deck-session-mark (agent-shell-deck-session shell)))))

(ert-deftest agent-shell-deck-integration-error-marks-failed ()
  (agent-shell-deck-test--with-shell shell
    (agent-shell-deck-test--submit shell "fail")
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'failed)))
    (should (equal (agent-shell-deck-session-detail (agent-shell-deck-session shell))
                   "mock failure"))))

(ert-deftest agent-shell-deck-integration-process-exit ()
  (agent-shell-deck-test--with-shell shell
    (agent-shell-deck-test--submit shell "exit")
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'exited)))
    ;; Dying in a turn, the agent first failed its request; acp's
    ;; message, with the exit status, stays the reason.
    (should (string-match-p "exited abnormally with code 3"
                            (agent-shell-deck-session-detail (agent-shell-deck-session shell))))
    (should (agent-shell-deck-session-attention-p (agent-shell-deck-session shell)))
    (agent-shell-deck-acknowledge (list shell))
    (should (eq (agent-shell-deck-test--state shell) 'exited))
    (should-not (agent-shell-deck-session-attention-p (agent-shell-deck-session shell)))))

(ert-deftest agent-shell-deck-integration-kill-updates-dashboard ()
  (agent-shell-deck-test--with-shell shell
    (let ((dashboard (agent-shell-deck-dashboard-buffer "*deck-test-dashboard*")))
      (unwind-protect
          (progn
            (display-buffer dashboard '(display-buffer-pop-up-window))
            (agent-shell-deck-dashboard--print)
            (let ((kill-buffer-query-functions nil))
              (kill-buffer shell))
            (agent-shell-deck-test--wait
             (lambda ()
               (with-current-buffer dashboard
                 (save-excursion
                   (goto-char (point-min))
                   (search-forward "No agent-shell sessions" nil t))))))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-integration-mode-off-stops-tracking ()
  (agent-shell-deck-test--with-shell shell
    (let ((done nil))
      (agent-shell-deck-mode -1)
      (agent-shell-subscribe-to :shell-buffer shell :event 'turn-complete
                                :on-event (lambda (_) (setq done t)))
      (agent-shell-deck-test--submit shell "hello")
      (agent-shell-deck-test--wait (lambda () done))
      (should-not (buffer-local-value 'agent-shell-deck--mark shell)))))

(ert-deftest agent-shell-deck-integration-dashboard-updates ()
  (agent-shell-deck-test--with-shell shell
    (let ((dashboard (agent-shell-deck-dashboard-buffer "*deck-test-dashboard*")))
      (unwind-protect
          (progn
            ;; Shown in a window of its own: hidden dashboards wait.
            (display-buffer dashboard '(display-buffer-pop-up-window))
            (agent-shell-deck-test--submit shell "hello")
            (agent-shell-deck-test--wait
             (lambda ()
               (with-current-buffer dashboard
                 (save-excursion
                   (goto-char (point-min))
                   (search-forward "(1, 1 needs you)" nil t))))))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-integration-view-buffer ()
  ;; With agent-shell's viewport preference, a shell is shown through its
  ;; viewport, created once; without, through itself.
  (agent-shell-deck-test--with-shell shell
    (let ((agent-shell-prefer-viewport-interaction nil))
      (should (eq (agent-shell-deck-compat-view-buffer shell) shell))
      (should-not (agent-shell-deck-compat-viewport shell)))
    (let* ((agent-shell-prefer-viewport-interaction t)
           (viewport (agent-shell-deck-compat-view-buffer shell)))
      (should (provided-mode-derived-p (buffer-local-value 'major-mode viewport)
                                       '(agent-shell-viewport-view-mode
                                         agent-shell-viewport-edit-mode)))
      (should (eq (agent-shell-deck-compat-shell-for-buffer viewport) shell))
      (should (eq (agent-shell-deck-compat-view-buffer shell) viewport))
      (should (eq (agent-shell-deck-compat-viewport shell) viewport)))))

(ert-deftest agent-shell-deck-integration-rename-keeps-viewport ()
  (agent-shell-deck-test--with-shell shell
    (let ((viewport (let ((agent-shell-prefer-viewport-interaction t))
                      (agent-shell-deck-compat-view-buffer shell))))
      (agent-shell-deck-compat-rename shell "deck renamed")
      (should (equal (buffer-name shell) "deck renamed"))
      (should (eq (agent-shell-deck-compat-shell-for-buffer viewport) shell))
      (should (eq (agent-shell-deck-compat-viewport shell) viewport)))))

(ert-deftest agent-shell-deck-integration-start-shows-viewport ()
  ;; Started as agent-shell starts a new shell with the preference: the
  ;; viewport is shown, the shell is not.
  (let ((agent-shell-prefer-viewport-interaction t))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer (get-buffer-create "*deck-test-start*"))
      (agent-shell-deck-test--with-shell shell
        (let ((viewport (agent-shell-deck-compat-viewport shell)))
          (should viewport)
          (should (assq viewport (window-prev-buffers)))
          (should-not (assq shell (window-prev-buffers))))))))

(ert-deftest agent-shell-deck-integration-restart-keeps-directory ()
  ;; agent-shell's restart kills the shell first, so the new one's
  ;; directory comes from `agent-shell-cwd': the project root, here a
  ;; project enclosing the session's directory.
  (agent-shell-deck-test--with-shell shell
    (let* ((name (buffer-name shell))
           (expected (file-name-as-directory directory))
           (parent (file-name-directory (directory-file-name expected)))
           (project-find-functions
            (list (lambda (d) (when (file-in-directory-p d parent) (cons 'transient parent))))))
      (agent-shell-deck-compat-restart shell)
      (let ((new (get-buffer name)))
        (unwind-protect
            (progn
              (should (buffer-live-p new))
              (should-not (eq new shell))
              (should (equal (buffer-local-value 'default-directory new) expected)))
          (when (buffer-live-p new)
            (let ((kill-buffer-query-functions nil))
              (kill-buffer new))))))))

(ert-deftest agent-shell-deck-integration-viewport-resolves-to-shell ()
  (agent-shell-deck-test--with-shell shell
    (let ((viewport (get-buffer-create (concat (buffer-name shell) " [viewport]")))
          (orphan (get-buffer-create "unrelated [viewport]")))
      (unwind-protect
          (progn
            ;; Only the major mode matters to the resolution.
            (with-current-buffer viewport (setq major-mode 'agent-shell-viewport-view-mode))
            (with-current-buffer orphan (setq major-mode 'agent-shell-viewport-view-mode))
            (should (eq (agent-shell-deck-compat-shell-for-buffer viewport) shell))
            (should (eq (agent-shell-deck-compat-shell-for-buffer shell) shell))
            (should-not (agent-shell-deck-compat-shell-for-buffer orphan)))
        (kill-buffer viewport)
        (kill-buffer orphan)))))

(ert-deftest agent-shell-deck-integration-session-refused-shows-reason ()
  ;; agent-shell fails a shell whose session cannot be created and shuts
  ;; its agent down; the deck shows it exited, with the agent's error.
  (skip-unless (executable-find "python3"))
  (let* ((agent-shell-deck-notifiers nil)
         (agent-shell-inhibit-system-sleep nil)
         (agent-shell-show-welcome-message nil)
         (agent-shell-transcript-file-path-function nil)
         (shell-maker-prompt-before-killing-buffer nil)
         (directory (make-temp-file "deck-test-" t))
         (shell nil))
    (unwind-protect
        (progn
          (agent-shell-deck-mode 1)
          (setq shell (agent-shell-deck-compat-start
                       :directory directory
                       :config (agent-shell-deck-test--mock-config "--fail-new")))
          (switch-to-buffer (get-buffer-create "*deck-test-other*"))
          (agent-shell-deck-test--wait
           (lambda () (eq (agent-shell-deck-test--state shell) 'exited)))
          (let ((session (agent-shell-deck-session shell)))
            (should (eq (agent-shell-deck-session-mark session) 'failed))
            (should (equal (agent-shell-deck-session-detail session) "mock session refused"))))
      (when (buffer-live-p shell)
        (let ((kill-buffer-query-functions nil))
          (kill-buffer shell)))
      (agent-shell-deck-mode -1)
      (delete-directory directory t))))

(ert-deftest agent-shell-deck-integration-reload-tracks-new-buffer ()
  (agent-shell-deck-test--with-shell shell
    (agent-shell-deck-test--submit shell "hello")
    (agent-shell-deck-test--wait
     (lambda () (eq (agent-shell-deck-test--state shell) 'unread)))
    ;; The restarted shell gets its base name back, without the title
    ;; the first turn gave it, so find it by directory.
    (let ((old shell))
      (agent-shell-deck-reload (list shell))
      (should-not (buffer-live-p old))
      (let ((new (seq-find (lambda (buffer)
                             (equal (buffer-local-value 'default-directory buffer)
                                    (file-name-as-directory directory)))
                           (agent-shell-deck-compat-buffers))))
        (should (agent-shell-deck-compat-shell-p new))
        (should (buffer-local-value 'agent-shell-deck--token new))
        (setq shell new)
        (agent-shell-deck-test--wait
         (lambda () (memq (agent-shell-deck-test--state new) '(ready starting))))))))

(ert-deftest agent-shell-deck-integration-workspace-new-session-in-main-area ()
  ;; A display rule like many users have: agent shells in a dedicated
  ;; window to the right.  Inside the workspace, sessions started
  ;; through the deck still land in the main area, both with immediate
  ;; display (new) and agent-shell's deferred display (resume).
  (skip-unless (executable-find "python3"))
  (require 'agent-shell-deck-workspace)
  (let* ((display-buffer-alist
          '(((derived-mode . agent-shell-mode)
             (display-buffer-reuse-window display-buffer-in-direction)
             (direction . right) (dedicated . agent))))
         (agent-shell-deck-notifiers nil)
         (agent-shell-inhibit-system-sleep nil)
         (agent-shell-show-welcome-message nil)
         (shell-maker-prompt-before-killing-buffer nil)
         (directory (make-temp-file "deck-test-" t))
         (tabs (length (funcall tab-bar-tabs-function)))
         (shells nil))
    (unwind-protect
        (progn
          (agent-shell-deck-mode 1)
          (set-frame-size (selected-frame) 160 50)
          (agent-shell-deck-workspace)
          (dolist (resume '(nil t))
            (let ((shell (if resume
                             (agent-shell-deck-resume directory (agent-shell-deck-test--mock-config))
                           (agent-shell-deck-new directory (agent-shell-deck-test--mock-config)))))
              (push shell shells)
              (agent-shell-deck-test--wait
               (lambda () (eq (agent-shell-deck-test--state shell) 'ready)))
              (agent-shell-deck-test--wait (lambda () (get-buffer-window shell)))
              (should (equal (mapcar #'window-buffer
                                     (agent-shell-deck-workspace--main-windows))
                             (list shell)))
              (should (agent-shell-deck-workspace--sidebar-window)))))
      (dolist (shell shells)
        (when (buffer-live-p shell) (kill-buffer shell)))
      (while (> (length (funcall tab-bar-tabs-function)) tabs)
        (tab-bar-close-tab))
      (dolist (name (list agent-shell-deck-workspace--sidebar-name
                          agent-shell-deck-dashboard-buffer-name))
        (when (get-buffer name) (kill-buffer name)))
      (agent-shell-deck-mode -1)
      (delete-directory directory t))))

(ert-deftest agent-shell-deck-integration-workspace-restores-saved-sessions ()
  ;; After restarting Emacs, the empty workspace offers agent-shell's
  ;; saved sessions and shows the first restored one in its main area,
  ;; though agent-shell alone would pop up a window for it.
  (skip-unless (executable-find "python3"))
  (require 'agent-shell-deck-workspace)
  (let* ((agent-shell-display-action '(display-buffer-pop-up-window))
         (agent-shell-agent-configs (list (agent-shell-deck-test--mock-config "--load")))
         (agent-shell-deck-notifiers nil)
         (agent-shell-inhibit-system-sleep nil)
         (agent-shell-show-welcome-message nil)
         (agent-shell-transcript-file-path-function nil)
         (shell-maker-prompt-before-killing-buffer nil)
         (directory (file-name-as-directory (make-temp-file "deck-test-" t)))
         (tabs (length (funcall tab-bar-tabs-function)))
         (asked nil)
         (shell nil))
    (unwind-protect
        (progn
          (make-directory (file-name-directory agent-shell--saved-sessions-file) t)
          (with-temp-file agent-shell--saved-sessions-file
            (prin1 `(((:identifier . mock)
                      (:session-id . "mock-session-1")
                      (:cwd . ,directory)
                      (:buffer-name . "Mock @ saved")
                      (:fixed-name . nil)))
                   (current-buffer)))
          (agent-shell-deck-mode 1)
          (set-frame-size (selected-frame) 160 50)
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (prompt) (setq asked prompt) t)))
            (agent-shell-deck-workspace))
          (should (string-match-p "Restore 1 agent-shell session" asked))
          (setq shell (car (agent-shell-deck-compat-buffers)))
          (should (equal (buffer-local-value 'default-directory shell) directory))
          (agent-shell-deck-test--wait
           (lambda () (eq (agent-shell-deck-test--state shell) 'ready)))
          (should (equal (agent-shell-deck-compat-session-id shell) "mock-session-1"))
          (should (equal (mapcar #'window-buffer (agent-shell-deck-workspace--main-windows))
                         (list shell)))
          (should (agent-shell-deck-workspace--sidebar-window))
          (should-not (file-exists-p agent-shell--saved-sessions-file)))
      (when (buffer-live-p shell) (kill-buffer shell))
      (while (> (length (funcall tab-bar-tabs-function)) tabs)
        (tab-bar-close-tab))
      (dolist (buffer (buffer-list))
        (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                       'agent-shell-deck-dashboard-mode)
          (kill-buffer buffer)))
      (when (file-exists-p agent-shell--saved-sessions-file)
        (delete-file agent-shell--saved-sessions-file))
      (agent-shell-deck-mode -1)
      (delete-directory directory t))))

(ert-deftest agent-shell-deck-integration-project-workspace-starts-agent ()
  ;; C-x p p to a project without sessions, with the workspace as the
  ;; switch command: the chosen agent starts in the project root and
  ;; fills the main area of the project's new tab, though agent-shell
  ;; alone would pop up a window for it.
  (skip-unless (executable-find "python3"))
  (require 'agent-shell-deck-workspace)
  (let* ((agent-shell-display-action '(display-buffer-pop-up-window))
         (agent-shell-deck-notifiers nil)
         (agent-shell-inhibit-system-sleep nil)
         (agent-shell-show-welcome-message nil)
         (shell-maker-prompt-before-killing-buffer nil)
         (directory (file-name-as-directory (make-temp-file "deck-test-" t)))
         (project-list-file (expand-file-name "projects.eld" user-emacs-directory))
         (project-switch-commands #'agent-shell-deck-workspace-project)
         (tabs (length (funcall tab-bar-tabs-function)))
         (shell nil))
    (unwind-protect
        (progn
          ;; A Git checkout, as far as project.el and the deck look.
          (make-directory (expand-file-name ".git" directory))
          (write-region "ref: refs/heads/main\n" nil (expand-file-name ".git/HEAD" directory))
          (agent-shell-deck-mode 1)
          (set-frame-size (selected-frame) 160 50)
          (cl-letf (((symbol-function 'agent-shell-deck-compat-select-config)
                     (lambda (_prompt) (agent-shell-deck-test--mock-config))))
            (project-switch-project directory))
          (agent-shell-deck-test--wait
           (lambda ()
             (setq shell (seq-find (lambda (buffer)
                                     (equal (buffer-local-value 'default-directory buffer)
                                            directory))
                                   (agent-shell-deck-compat-buffers)))))
          (agent-shell-deck-test--wait
           (lambda () (eq (agent-shell-deck-test--state shell) 'ready)))
          (should (equal (agent-shell-deck-workspace--current-scope) directory))
          (should (equal (mapcar #'window-buffer (agent-shell-deck-workspace--main-windows))
                         (list shell)))
          (should (memq shell (mapcar #'agent-shell-deck-session-buffer
                                      (agent-shell-deck-workspace--sessions directory))))
          (should (agent-shell-deck-workspace--sidebar-window)))
      (when (buffer-live-p shell) (kill-buffer shell))
      (while (> (length (funcall tab-bar-tabs-function)) tabs)
        (tab-bar-close-tab))
      (dolist (buffer (buffer-list))
        (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                       'agent-shell-deck-dashboard-mode)
          (kill-buffer buffer)))
      (agent-shell-deck-mode -1)
      (delete-directory directory t))))

;;;; Sending prompts

(defun agent-shell-deck-test--record-prompts (shell)
  "Return a function returning the prompts SHELL has submitted so far."
  (let ((prompts nil))
    (agent-shell-subscribe-to
     :shell-buffer shell :event 'input-submitted
     :on-event (lambda (event)
                 (push (map-nested-elt event '(:data :prompt)) prompts)))
    (lambda () (reverse prompts))))

(defun agent-shell-deck-test--type (shell text)
  "Type TEXT at the prompt of SHELL without submitting it."
  (with-current-buffer shell
    (goto-char (point-max))
    (insert text)))

(ert-deftest agent-shell-deck-integration-insert-merges-drafts ()
  ;; Why sending checks for drafts: agent-shell's own insertion submits
  ;; whatever is typed at the prompt together with the new text.
  (agent-shell-deck-test--with-shell shell
    (let ((prompts (agent-shell-deck-test--record-prompts shell)))
      (agent-shell-deck-test--type shell "half typed")
      (agent-shell-insert :text "hello" :submit t :no-focus t :shell-buffer shell)
      (agent-shell-deck-test--wait (lambda () (funcall prompts)))
      (should (string-match-p "half typed" (car (funcall prompts)))))))

(ert-deftest agent-shell-deck-integration-send-skips-draft ()
  (agent-shell-deck-test--with-shell shell
    (let ((prompts (agent-shell-deck-test--record-prompts shell)))
      (agent-shell-deck-test--type shell "half typed")
      (agent-shell-deck-send (list shell) "hello")
      (accept-process-output nil 0.3)
      (should-not (funcall prompts))
      (should (string-suffix-p "half typed"
                               (with-current-buffer shell
                                 (buffer-substring-no-properties (point-min) (point-max))))))))

(ert-deftest agent-shell-deck-integration-send-idle ()
  (agent-shell-deck-test--with-shell shell
    (let ((prompts (agent-shell-deck-test--record-prompts shell)))
      (agent-shell-deck-send (list shell) "hello")
      (agent-shell-deck-test--wait
       (lambda () (eq (agent-shell-deck-test--state shell) 'unread)))
      (should (equal (funcall prompts) '("hello")))
      ;; Sent without showing the shell.
      (should-not (get-buffer-window shell)))))

(ert-deftest agent-shell-deck-integration-send-busy-queues ()
  (agent-shell-deck-test--with-shell shell
    (let ((prompts (agent-shell-deck-test--record-prompts shell)))
      (agent-shell-deck-test--submit shell "delay")
      (agent-shell-deck-test--wait
       (lambda () (eq (agent-shell-deck-test--state shell) 'working)))
      (agent-shell-deck-send (list shell) "after")
      (should (equal (funcall prompts) '("delay")))
      (agent-shell-deck-test--wait (lambda () (member "after" (funcall prompts))))
      (agent-shell-deck-test--wait
       (lambda () (eq (agent-shell-deck-test--state shell) 'unread))))))

(ert-deftest agent-shell-deck-integration-send-busy-keeps-draft ()
  ;; Queueing does not touch the prompt, so a draft is no reason to skip.
  (agent-shell-deck-test--with-shell shell
    (let ((prompts (agent-shell-deck-test--record-prompts shell)))
      (agent-shell-deck-test--submit shell "delay")
      (agent-shell-deck-test--wait
       (lambda () (eq (agent-shell-deck-test--state shell) 'working)))
      (agent-shell-deck-test--type shell "half typed")
      (agent-shell-deck-send (list shell) "after")
      (agent-shell-deck-test--wait (lambda () (member "after" (funcall prompts))))
      (should-not (seq-some (lambda (p) (string-match-p "half typed" p)) (funcall prompts)))
      (agent-shell-deck-test--wait
       (lambda () (with-current-buffer shell
                    (string-suffix-p "half typed"
                                     (buffer-substring-no-properties (point-min) (point-max)))))))))

(ert-deftest agent-shell-deck-integration-send-while-starting-skips ()
  ;; A starting shell would only take the prompt later, after a draft
  ;; typed meanwhile, so it is skipped instead.
  (skip-unless (executable-find "python3"))
  (let* ((agent-shell-deck-notifiers nil)
         (agent-shell-inhibit-system-sleep nil)
         (shell-maker-prompt-before-killing-buffer nil)
         (agent-shell-show-welcome-message nil)
         (agent-shell-transcript-file-path-function nil)
         (directory (make-temp-file "deck-test-" t))
         (messages nil)
         shell)
    (unwind-protect
        (progn
          (agent-shell-deck-mode 1)
          (setq shell (agent-shell-deck-compat-start
                       :directory directory
                       :config (agent-shell-deck-test--mock-config)))
          (cl-letf (((symbol-function 'message)
                     (lambda (format &rest args)
                       (push (apply #'format-message format args) messages))))
            (agent-shell-deck-send (list shell) "early"))
          (should (string-match-p "skipped 1: .*: No agent session yet (starting, or it failed to start)" (car messages))))
      (when (buffer-live-p shell)
        (let ((kill-buffer-query-functions nil))
          (kill-buffer shell)))
      (agent-shell-deck-mode -1)
      (delete-directory directory t))))

(ert-deftest agent-shell-deck-integration-send-fails-closed ()
  ;; If agent-shell no longer has the private draft accessor, nothing is
  ;; sent to an idle shell: it could hold a draft.
  (agent-shell-deck-test--with-shell shell
    (let ((prompts (agent-shell-deck-test--record-prompts shell))
          (messages nil))
      (agent-shell-deck-test--type shell "half typed")
      (cl-letf (((symbol-function 'agent-shell--prompt-input) nil)
                ((symbol-function 'message)
                 (lambda (format &rest args)
                   (push (apply #'format-message format args) messages))))
        (agent-shell-deck-send (list shell) "hello"))
      (accept-process-output nil 0.2)
      (should-not (funcall prompts))
      (should (string-match-p "Cannot check for unsent input" (car messages))))))

(ert-deftest agent-shell-deck-integration-bulk-restart-keeps-window ()
  (agent-shell-deck-test--with-shell first
    (let* ((second (agent-shell-deck-compat-start
                    :directory (buffer-local-value 'default-directory first)
                    :config (agent-shell-deck-test--mock-config)))
           (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (unwind-protect
          (progn
            (switch-to-buffer dashboard)
            (agent-shell-deck-test--wait
             (lambda () (eq (agent-shell-deck-test--state second) 'ready)))
            (let ((names (list (buffer-name first) (buffer-name second))))
              (agent-shell-deck-reload (list first second))
              (should (eq (window-buffer) dashboard))
              (setq first (get-buffer (car names)))
              (setq second (get-buffer (cadr names)))))
        ;; Every shell in the test's directory, restarted or not, so a
        ;; failure here leaves none to the next test.
        (dolist (shell (agent-shell-deck-compat-buffers))
          (when (equal (buffer-local-value 'default-directory shell)
                       (file-name-as-directory directory))
            (let ((kill-buffer-query-functions nil))
              (kill-buffer shell))))
        (kill-buffer dashboard)))))

(provide 'agent-shell-deck-integration-test)
;;; agent-shell-deck-integration-test.el ends here
