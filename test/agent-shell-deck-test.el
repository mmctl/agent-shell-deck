;;; agent-shell-deck-test.el --- Unit tests for agent-shell-deck -*- lexical-binding: t; -*-

;;; Commentary:

;; Unit tests replace the agent-shell boundary (agent-shell-deck-compat-*)
;; with a fake whose state each test controls.  Everything above that
;; boundary runs for real.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'agent-shell-deck)
(require 'agent-shell-deck-dashboard)

;; Fake sessions live in temporary directories, which tests expect to be
;; outside any project.
(when-let* ((project (project-current nil temporary-file-directory)))
  (error "Tests need temporary directories outside any project, but %s is in %s; \
set TMPDIR elsewhere" temporary-file-directory (project-root project)))

;;;; Fake agent-shell boundary

(defvar agent-shell-deck-test--fake nil
  "Alist from fake shell buffer to its plist of upstream state.")

(defvar agent-shell-deck-test--restores 0
  "Times the deck offered to restore saved sessions.")

(defun agent-shell-deck-test--get (buffer key)
  "Return fake upstream KEY of BUFFER."
  (plist-get (alist-get buffer agent-shell-deck-test--fake) key))

(defun agent-shell-deck-test--put (buffer key value)
  "Set fake upstream KEY of BUFFER to VALUE."
  (setf (alist-get buffer agent-shell-deck-test--fake)
        (plist-put (alist-get buffer agent-shell-deck-test--fake) key value)))

(defmacro agent-shell-deck-test--with-fake (&rest body)
  "Run BODY with the compat layer replaced by the fake."
  (declare (indent 0))
  `(let ((agent-shell-deck-test--fake nil)
         (agent-shell-deck-test--restores 0)
         (agent-shell-deck-notifiers nil)
         (agent-shell-deck-update-functions nil)
         (mode-was agent-shell-deck-mode)
         (global-mode-string global-mode-string)
         (agent-shell-deck--mode-line-string nil))
     (cl-letf (((symbol-function 'agent-shell-deck-compat-buffers)
                (lambda () (seq-filter #'buffer-live-p
                                       (mapcar #'car agent-shell-deck-test--fake))))
               ((symbol-function 'agent-shell-deck-compat-shell-p)
                (lambda (b) (and (buffer-live-p b) (assq b agent-shell-deck-test--fake) t)))
               ((symbol-function 'agent-shell-deck-compat-shell-for-buffer)
                (lambda (b)
                  (and (buffer-live-p b)
                       (if (assq b agent-shell-deck-test--fake)
                           b
                         (car (seq-find (lambda (entry)
                                          (eq (plist-get (cdr entry) :viewport) b))
                                        agent-shell-deck-test--fake))))))
               ((symbol-function 'agent-shell-deck-compat-view-buffer)
                #'agent-shell-deck-test--view-buffer)
               ((symbol-function 'agent-shell-deck-compat-status)
                (lambda (b) (agent-shell-deck-test--get b :status)))
               ((symbol-function 'agent-shell-deck-compat-initialized-p)
                (lambda (b) (not (agent-shell-deck-test--get b :starting))))
               ((symbol-function 'agent-shell-deck-compat-session-id)
                (lambda (b) (agent-shell-deck-test--get b :session-id)))
               ((symbol-function 'agent-shell-deck-compat-title)
                (lambda (b) (agent-shell-deck-test--get b :title)))
               ((symbol-function 'agent-shell-deck-compat-model)
                (lambda (b) (agent-shell-deck-test--get b :model)))
               ((symbol-function 'agent-shell-deck-compat-agent-name)
                (lambda (_) "Fake"))
               ((symbol-function 'agent-shell-deck-compat-process)
                (lambda (b) (agent-shell-deck-test--get b :process)))
               ((symbol-function 'agent-shell-deck-compat-watch-process) #'ignore)
               ((symbol-function 'agent-shell-deck-compat-subscribe)
                (lambda (&rest _) 'token))
               ((symbol-function 'agent-shell-deck-compat-unsubscribe) #'ignore)
               ;; The real one reads, and deletes, the user's saved sessions.
               ((symbol-function 'agent-shell-deck-compat-restore-saved)
                (lambda () (cl-incf agent-shell-deck-test--restores)))
               ((symbol-function 'agent-shell-deck--schedule-update) #'ignore))
       (unwind-protect (progn ,@body)
         ;; Commands enable the mode, which hooks into the real
         ;; agent-shell and window changes; leave it as it was.
         (when (and agent-shell-deck-mode (not mode-was))
           (agent-shell-deck-mode -1))
         (dolist (entry agent-shell-deck-test--fake)
           (dolist (buffer (list (car entry) (plist-get (cdr entry) :viewport)))
             (when (buffer-live-p buffer)
               (kill-buffer buffer))))))))

(defconst agent-shell-deck-test--kinds
  '(permission input unread failed exited reminder)
  "Every notification kind.")

(defvar agent-shell-deck-test--notified nil
  "Notifications recorded by `agent-shell-deck-test--record', newest first.")

(defun agent-shell-deck-test--record (buffer kind detail)
  "Record the KIND notification with DETAIL about BUFFER."
  (push (list buffer kind detail) agent-shell-deck-test--notified))

(defmacro agent-shell-deck-test--with-recorded (&rest body)
  "Run BODY recording notifications of every kind; return them, oldest first."
  (declare (indent 0))
  `(let ((agent-shell-deck-test--notified nil)
         (agent-shell-deck-notifiers
          (mapcar (lambda (kind) (list kind #'agent-shell-deck-test--record))
                  agent-shell-deck-test--kinds)))
     ,@body
     (reverse agent-shell-deck-test--notified)))

(defun agent-shell-deck-test--view-buffer (buffer)
  "Return the buffer showing fake shell BUFFER, as the compat layer does.
With `agent-shell-prefer-viewport-interaction', that is its viewport,
created on first use in a directory unrelated to the shell's."
  (if (not agent-shell-prefer-viewport-interaction)
      buffer
    (or (agent-shell-deck-test--get buffer :viewport)
        (let ((viewport (generate-new-buffer (concat (buffer-name buffer) " [viewport]"))))
          (with-current-buffer viewport
            (setq default-directory temporary-file-directory))
          (agent-shell-deck-test--put buffer :viewport viewport)
          viewport))))

(defun agent-shell-deck-test--shell (name &rest plist)
  "Create fake shell buffer NAME with upstream state PLIST; track it."
  (let ((buffer (generate-new-buffer name)))
    (setf (alist-get buffer agent-shell-deck-test--fake)
          (append plist (list :status 'ready)))
    (with-current-buffer buffer
      (setq default-directory temporary-file-directory))
    (agent-shell-deck--track buffer)
    buffer))

(defun agent-shell-deck-test--state (buffer)
  "Return the displayed state of fake shell BUFFER."
  (agent-shell-deck-session-state (agent-shell-deck-session buffer)))

(defun agent-shell-deck-test--event (buffer type &rest data)
  "Deliver event TYPE with DATA (a plist) to the tracking of BUFFER."
  (agent-shell-deck--handle-event
   buffer type (cl-loop for (k v) on data by #'cddr collect (cons k v))))

;;;; Status and state

(ert-deftest agent-shell-deck-test-status-mapping ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (should (eq (agent-shell-deck-test--state shell) 'ready))
      (agent-shell-deck-test--put shell :status 'busy)
      (should (eq (agent-shell-deck-test--state shell) 'working))
      (agent-shell-deck-test--put shell :status 'blocked)
      (should (eq (agent-shell-deck-test--state shell) 'permission))
      (agent-shell-deck-test--put shell :starting t)
      (should (eq (agent-shell-deck-test--state shell) 'starting)))))

(ert-deftest agent-shell-deck-test-blocked-on-question-is-input ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--put shell :status 'blocked)
      (agent-shell-deck-test--event shell 'elicitation-request :request-id 1)
      (should (eq (agent-shell-deck-test--state shell) 'input))
      ;; A permission request alongside the question wins.
      (agent-shell-deck-test--event shell 'permission-request :request-id 2)
      (should (eq (agent-shell-deck-test--state shell) 'permission))
      (agent-shell-deck-test--event shell 'permission-response :request-id 2)
      (should (eq (agent-shell-deck-test--state shell) 'input)))))

(ert-deftest agent-shell-deck-test-blocked-without-known-request-is-permission ()
  ;; Requests made before tracking started are unknown; blocked then
  ;; conservatively means a permission prompt, as upstream defines it.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--put shell :status 'blocked)
      (should (eq (agent-shell-deck-test--state shell) 'permission)))))

(ert-deftest agent-shell-deck-test-dead-process-is-exited ()
  (agent-shell-deck-test--with-fake
    (let* ((process (make-process :name "deck-test" :command '("true")))
           (shell (agent-shell-deck-test--shell "s" :process process)))
      (while (process-live-p process)
        (accept-process-output process 0.05))
      (should (eq (agent-shell-deck-test--state shell) 'exited))
      ;; Exit seen without an exit notification needs no attention...
      (should-not (agent-shell-deck-session-attention-p (agent-shell-deck-session shell))))))

(ert-deftest agent-shell-deck-test-exit-after-failure-keeps-reason ()
  ;; An agent dying mid-turn fails its pending request first (acp reports
  ;; the exit status there), then exits; the exit keeps that reason.
  (agent-shell-deck-test--with-fake
    (let* ((shell (agent-shell-deck-test--shell "s"))
           (agent-shell-deck-mode t)
           (reason "Agent process ended before completing request: exited abnormally with code 3")
           (notified (agent-shell-deck-test--with-recorded
                       (agent-shell-deck-test--event shell 'error :message reason)
                       (agent-shell-deck--on-exit shell))))
      (should (eq (agent-shell-deck-test--state shell) 'exited))
      (should (equal (agent-shell-deck-session-detail (agent-shell-deck-session shell)) reason))
      (should (equal (mapcar #'cdr notified) `((failed ,reason) (exited ,reason))))
      ;; A failure already acknowledged is not the exit's reason.
      (let ((other (agent-shell-deck-test--shell "other")))
        (agent-shell-deck-test--event other 'error :message "old")
        (agent-shell-deck-acknowledge (list other))
        (agent-shell-deck--on-exit other)
        (should (equal (agent-shell-deck-session-detail (agent-shell-deck-session other))
                       "agent process exited"))))))

(ert-deftest agent-shell-deck-test-exit-notification-marks-failed ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (agent-shell-deck-mode t))
      (agent-shell-deck--on-exit shell)
      (let ((session (agent-shell-deck-session shell)))
        (should (eq (agent-shell-deck-session-state session) 'exited))
        (should (agent-shell-deck-session-attention-p session))
        (should (equal (agent-shell-deck-session-detail session) "agent process exited")))
      (agent-shell-deck-acknowledge (list shell))
      (should (eq (agent-shell-deck-test--state shell) 'exited))
      (should-not (agent-shell-deck-session-attention-p (agent-shell-deck-session shell))))))

(ert-deftest agent-shell-deck-test-exit-ignored-for-killed-buffer ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (agent-shell-deck-mode t))
      (kill-buffer shell)
      (should-not (agent-shell-deck-test--with-recorded
                    (agent-shell-deck--on-exit shell))))))

;;;; Event transitions and acknowledgement

(ert-deftest agent-shell-deck-test-turn-complete-marks-unread ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
      (should (eq (agent-shell-deck-test--state shell) 'unread))
      (should-not (agent-shell-deck-session-detail (agent-shell-deck-session shell)))
      (should (agent-shell-deck-session-attention-p (agent-shell-deck-session shell))))))

(ert-deftest agent-shell-deck-test-unusual-stop-reason-is-recorded ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "max_tokens")
      (should (eq (agent-shell-deck-test--state shell) 'unread))
      (should (equal (agent-shell-deck-session-detail (agent-shell-deck-session shell))
                     "token limit reached")))))

(ert-deftest agent-shell-deck-test-cancelled-turn-is-not-unread ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "cancelled")
      (should (eq (agent-shell-deck-test--state shell) 'ready)))))

(ert-deftest agent-shell-deck-test-error-marks-failed ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'error :message "boom")
      (should (eq (agent-shell-deck-test--state shell) 'failed))
      (should (equal (agent-shell-deck-session-detail (agent-shell-deck-session shell)) "boom")))))

(ert-deftest agent-shell-deck-test-input-clears-mark ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
      (agent-shell-deck-test--event shell 'input-submitted)
      (should-not (agent-shell-deck-session-mark (agent-shell-deck-session shell))))))

(ert-deftest agent-shell-deck-test-working-hides-mark ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'error :message "boom")
      (agent-shell-deck-test--put shell :status 'busy)
      (should (eq (agent-shell-deck-test--state shell) 'working)))))

(ert-deftest agent-shell-deck-test-watched-shell-not-marked-unread ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (switch-to-buffer shell)
          (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
          (should (eq (agent-shell-deck-test--state shell) 'ready))
          ;; Errors are marked even when watched.
          (agent-shell-deck-test--event shell 'error :message "boom")
          (should (eq (agent-shell-deck-test--state shell) 'failed)))))))

(ert-deftest agent-shell-deck-test-unfocused-frame-is-not-watching ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) nil)))
        (save-window-excursion
          (switch-to-buffer shell)
          (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
          (should (eq (agent-shell-deck-test--state shell) 'unread)))))))

(ert-deftest agent-shell-deck-test-visit-shows-viewport-when-preferred ()
  ;; With agent-shell's viewport preference the deck shows the viewport,
  ;; also when the shell itself is visible already.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (save-window-excursion
        (delete-other-windows)
        (switch-to-buffer "*scratch*")
        (let ((agent-shell-prefer-viewport-interaction nil))
          (agent-shell-deck-visit shell)
          (should (eq (window-buffer) shell))
          (should-not (agent-shell-deck-test--get shell :viewport)))
        (let ((agent-shell-prefer-viewport-interaction t))
          (agent-shell-deck-visit shell)
          (should (eq (window-buffer) (agent-shell-deck-test--get shell :viewport)))
          (delete-other-windows)
          (switch-to-buffer "*scratch*")
          (let ((window (agent-shell-deck--display-other-window shell)))
            (should (eq (window-buffer window) (agent-shell-deck-test--get shell :viewport)))
            (should-not (eq window (selected-window)))))))))

(ert-deftest agent-shell-deck-test-viewport-counts-as-the-shell ()
  ;; Looking at a session's viewport is looking at the session.
  (agent-shell-deck-test--with-fake
    (let* ((agent-shell-prefer-viewport-interaction t)
           (shell (agent-shell-deck-test--shell "s"))
           (viewport (agent-shell-deck-compat-view-buffer shell)))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (switch-to-buffer viewport)
          (should-not (agent-shell-deck-test--with-recorded
                        (agent-shell-deck-test--event shell 'turn-complete
                                                      :stop-reason "end_turn")))
          (should (eq (agent-shell-deck-test--state shell) 'ready))
          (switch-to-buffer "*scratch*")
          (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
          (should (eq (agent-shell-deck-test--state shell) 'unread))
          (switch-to-buffer viewport)
          (agent-shell-deck--acknowledge-selected)
          (should (eq (agent-shell-deck-test--state shell) 'ready)))))))

(ert-deftest agent-shell-deck-test-selecting-a-window-acknowledges ()
  ;; Selecting a window that already shows the session, as opposed to
  ;; showing it in the selected window, runs the selection hook.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer "*scratch*")
          (let ((other (split-window)))
            (set-window-buffer other shell)
            (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
            (should (eq (agent-shell-deck-test--state shell) 'unread))
            (agent-shell-deck-mode 1)
            (unwind-protect
                (progn
                  (select-window other)
                  (run-hook-with-args 'window-selection-change-functions (selected-frame))
                  (should (eq (agent-shell-deck-test--state shell) 'ready)))
              (agent-shell-deck-mode -1))))))))

(ert-deftest agent-shell-deck-test-reload-one-session ()
  ;; A conversation is resumed without asking; losing one is confirmed.
  (agent-shell-deck-test--with-fake
    (let ((with-id (agent-shell-deck-test--shell "a" :session-id "s1"))
          (without (agent-shell-deck-test--shell "b"))
          (restarted nil)
          (asked 0)
          (answer nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-restart)
                 (lambda (buffer &optional id) (push (cons buffer id) restarted)))
                ((symbol-function 'y-or-n-p) (lambda (&rest _) (cl-incf asked) answer)))
        (agent-shell-deck-reload (list with-id))
        (should (equal restarted (list (cons with-id "s1"))))
        (should (= asked 0))
        (setq restarted nil)
        (should-error (agent-shell-deck-reload (list without)) :type 'user-error)
        (should-not restarted)
        (should (= asked 1))
        (setq answer t)
        (agent-shell-deck-reload (list with-id) t)
        (should (equal restarted (list (cons with-id nil))))
        (should (= asked 2))))))

(ert-deftest agent-shell-deck-test-acknowledge-on-visit ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (let ((agent-shell-deck-acknowledge-on-visit nil))
            (switch-to-buffer shell)
            (agent-shell-deck--acknowledge-selected)
            (should (eq (agent-shell-deck-test--state shell) 'unread)))
          (agent-shell-deck--acknowledge-selected)
          (should (eq (agent-shell-deck-test--state shell) 'ready)))))))

(ert-deftest agent-shell-deck-test-acknowledge-all ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-test--event a 'turn-complete :stop-reason "end_turn")
      (agent-shell-deck-test--event b 'error :message "x")
      (agent-shell-deck-acknowledge-all)
      (should-not (seq-some #'agent-shell-deck-session-attention-p (agent-shell-deck-sessions))))))

;;;; Notifications

(defmacro agent-shell-deck-test--with-timers (&rest body)
  "Run BODY with timers recorded in `timers' instead of started.
Each entry is (SECONDS FUNCTION . ARGS), newest first."
  (declare (indent 0))
  `(let ((timers nil))
     (cl-letf (((symbol-function 'run-at-time)
                (lambda (time _repeat function &rest args)
                  (push (cons time (cons function args)) timers))))
       ,@body)))

(defun agent-shell-deck-test--fire (timer)
  "Run the function of TIMER, as recorded by `agent-shell-deck-test--with-timers'."
  (apply (cadr timer) (cddr timer)))

(ert-deftest agent-shell-deck-test-notification-kinds-and-details ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (agent-shell-deck-mode t))
      (agent-shell-deck-test--with-timers
        (should
         (equal
          (agent-shell-deck-test--with-recorded
            (agent-shell-deck-test--event shell 'permission-request :request-id 1
                                          :tool-call '((:title . "touch file") (:kind . "execute")))
            (agent-shell-deck-test--event shell 'permission-request :request-id 2
                                          :tool-call '((:title . "  \n  Edit foo.el \nmore")))
            (agent-shell-deck-test--event shell 'permission-request :request-id 3)
            (agent-shell-deck-test--event shell 'elicitation-request :request-id 4
                                          :message "Which database?\nPick one.")
            (agent-shell-deck-test--event shell 'elicitation-request :request-id 5 :message "")
            (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
            (agent-shell-deck-test--event shell 'turn-complete :stop-reason "max_tokens")
            (agent-shell-deck-test--event shell 'turn-complete :stop-reason "something_new")
            (agent-shell-deck-test--event shell 'turn-complete :stop-reason "cancelled")
            (agent-shell-deck-test--event shell 'error :message "\nrate limited\nretry later")
            (agent-shell-deck--on-exit shell))
          `((,shell permission "touch file (execute)")
            (,shell permission "Edit foo.el")
            (,shell permission nil)
            (,shell input "Which database?")
            (,shell input nil)
            (,shell unread nil)
            (,shell unread "token limit reached")
            (,shell unread "something_new")
            (,shell failed "rate limited")
            ;; The exit keeps the failure that preceded it as its reason.
            (,shell exited "rate limited"))))))))

(ert-deftest agent-shell-deck-test-notifiers-routed-by-kind ()
  (agent-shell-deck-test--with-fake
    (let* ((shell (agent-shell-deck-test--shell "s"))
           (calls nil)
           (agent-shell-deck-notifiers
            `((permission ,(lambda (_ kind _) (push (cons 'first kind) calls))
                          ,(lambda (_ kind _) (push (cons 'second kind) calls))))))
      (agent-shell-deck-test--with-timers
        (agent-shell-deck-test--event shell 'permission-request :request-id 1)
        (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn"))
      (should (equal (reverse calls) '((first . permission) (second . permission)))))))

(ert-deftest agent-shell-deck-test-watched-session-not-notified ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (switch-to-buffer shell)
          (agent-shell-deck-test--with-timers
            (should-not
             (agent-shell-deck-test--with-recorded
               (agent-shell-deck-test--event shell 'permission-request :request-id 1)
               (mapc #'agent-shell-deck-test--fire timers)
               (agent-shell-deck-test--event shell 'error :message "boom")))))))))

(ert-deftest agent-shell-deck-test-notification-text ()
  (should (equal (agent-shell-deck-notification-text 'permission "touch file (execute)")
                 "permission requested: touch file (execute)"))
  (should (equal (agent-shell-deck-notification-text 'unread nil) "turn complete"))
  (should (equal (agent-shell-deck-notification-text 'reminder "an answer: Which database?")
                 "still waiting for an answer: Which database?"))
  (should (equal (agent-shell-deck-notification-text 'reminder nil) "still waiting")))

(ert-deftest agent-shell-deck-test-notify-echo ()
  (let ((buffer (generate-new-buffer "Claude<2>")))
    (unwind-protect
        (should (equal (agent-shell-deck-notify-echo buffer 'failed "boom")
                       "Claude<2>: failed: boom"))
      (kill-buffer buffer))))

(ert-deftest agent-shell-deck-test-reminder-while-pending ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (agent-shell-idle-timeout '((permission-request . 7) (elicitation-request . 9))))
      (agent-shell-deck-test--with-timers
        (should
         (equal
          (agent-shell-deck-test--with-recorded
            (agent-shell-deck-test--event shell 'permission-request :request-id 1
                                          :tool-call '((:title . "touch file") (:kind . "execute")))
            (agent-shell-deck-test--event shell 'elicitation-request :request-id 2
                                          :message "Which database?")
            (agent-shell-deck-test--event shell 'permission-request :request-id 3)
            (mapc #'agent-shell-deck-test--fire (reverse timers)))
          `((,shell permission "touch file (execute)")
            (,shell input "Which database?")
            (,shell permission nil)
            (,shell reminder "permission: touch file (execute)")
            (,shell reminder "an answer: Which database?")
            (,shell reminder "permission"))))
        (should (equal (mapcar #'car (reverse timers)) '(7 9 7)))))))

(ert-deftest agent-shell-deck-test-no-reminder-once-resolved ()
  (agent-shell-deck-test--with-fake
    (let ((answered (agent-shell-deck-test--shell "answered"))
          (interrupted (agent-shell-deck-test--shell "interrupted"))
          (killed (agent-shell-deck-test--shell "killed")))
      (agent-shell-deck-test--with-timers
        (should-not
         (seq-filter
          (lambda (notification) (eq (nth 1 notification) 'reminder))
          (agent-shell-deck-test--with-recorded
            (dolist (shell (list answered interrupted killed))
              (agent-shell-deck-test--event shell 'permission-request :request-id 1))
            (agent-shell-deck-test--event answered 'permission-response :request-id 1)
            (agent-shell-deck-test--event interrupted 'turn-complete :stop-reason "cancelled")
            (kill-buffer killed)
            (mapc #'agent-shell-deck-test--fire timers))))))))

(ert-deftest agent-shell-deck-test-steered-input-keeps-pending-requests ()
  ;; Input steered into a turn blocked on a request leaves the request
  ;; open upstream: it keeps its kind and its reminder.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--put shell :status 'blocked)
      (agent-shell-deck-test--with-timers
        (should
         (equal
          (agent-shell-deck-test--with-recorded
            (agent-shell-deck-test--event shell 'elicitation-request :request-id 1
                                          :message "Which database?")
            (agent-shell-deck-test--event shell 'input-submitted :prompt "use sqlite")
            (should (eq (agent-shell-deck-test--state shell) 'input))
            (mapc #'agent-shell-deck-test--fire timers))
          `((,shell input "Which database?")
            (,shell reminder "an answer: Which database?"))))))))

(ert-deftest agent-shell-deck-test-no-reminder-after-error-or-exit ()
  (agent-shell-deck-test--with-fake
    (let ((errored (agent-shell-deck-test--shell "errored"))
          (exited (agent-shell-deck-test--shell "exited"))
          (agent-shell-deck-mode t))
      (agent-shell-deck-test--with-timers
        (should-not
         (seq-filter
          (lambda (notification) (eq (nth 1 notification) 'reminder))
          (agent-shell-deck-test--with-recorded
            (dolist (shell (list errored exited))
              (agent-shell-deck-test--event shell 'permission-request :request-id 1))
            (agent-shell-deck-test--event errored 'error :message "boom")
            (agent-shell-deck--on-exit exited)
            (mapc #'agent-shell-deck-test--fire timers))))))))

(ert-deftest agent-shell-deck-test-reminder-follows-request-not-its-id ()
  ;; A request answered and followed by another with the same id gets
  ;; no reminder from the first one's timer.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-timers
        (should-not
         (seq-filter
          (lambda (notification) (eq (nth 1 notification) 'reminder))
          (agent-shell-deck-test--with-recorded
            (agent-shell-deck-test--event shell 'permission-request :request-id 1)
            (let ((first (car timers)))
              (agent-shell-deck-test--event shell 'permission-response :request-id 1)
              (agent-shell-deck-test--event shell 'permission-request :request-id 1)
              (agent-shell-deck-test--fire first)))))))))

(ert-deftest agent-shell-deck-test-no-reminder-after-mode-off ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-timers
        (should-not
         (seq-filter
          (lambda (notification) (eq (nth 1 notification) 'reminder))
          (agent-shell-deck-test--with-recorded
            (agent-shell-deck-test--event shell 'permission-request :request-id 1)
            (agent-shell-deck-mode -1)
            (mapc #'agent-shell-deck-test--fire timers))))))))

;;;; Desktop notifications

(defmacro agent-shell-deck-test--with-desktop (&rest body)
  "Run BODY with the D-Bus notification service replaced by a recorder.
BODY sees `popups', entries (ID . PARAMS) newest first, `closed', the
ids closed, and `capabilities', the server's capabilities.  Every kind
is routed to `agent-shell-deck-notify-desktop'."
  (declare (indent 0))
  `(let ((popups nil)
         (closed nil)
         (next-id 0)
         (capabilities '(:actions :body :body-markup))
         (capability-queries 0)
         (service t)
         (agent-shell-deck--desktop-notifications nil)
         (agent-shell-deck--desktop-capabilities 'unknown)
         (agent-shell-deck-notify-desktop-unfocused-only t)
         (agent-shell-deck-notifiers
          (mapcar (lambda (kind) (list kind #'agent-shell-deck-notify-desktop))
                  agent-shell-deck-test--kinds)))
     (skip-unless (require 'notifications nil t))
     (cl-letf (((symbol-function 'notifications-notify)
                (lambda (&rest params)
                  (let ((id (or (plist-get params :replaces-id) (cl-incf next-id))))
                    (push (cons id params) popups)
                    id)))
               ((symbol-function 'notifications-close-notification)
                (lambda (id &rest _) (push id closed)))
               ((symbol-function 'notifications-get-capabilities)
                (lambda (&rest _) (cl-incf capability-queries) capabilities))
               ((symbol-function 'dbus-ping) (lambda (&rest _) service)))
       ,@body)))

(ert-deftest agent-shell-deck-test-desktop-only-while-unfocused ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (focus nil))
      (agent-shell-deck-test--with-desktop
        (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) focus)))
          (agent-shell-deck-test--with-timers
            (agent-shell-deck-test--event shell 'permission-request :request-id 1)
            (should (= (length popups) 1))
            (setq focus 'unknown)
            (agent-shell-deck-test--event shell 'permission-request :request-id 2)
            (should (= (length popups) 2))
            (setq focus t)
            (agent-shell-deck-test--event shell 'permission-request :request-id 3)
            (should (= (length popups) 2))
            (let ((agent-shell-deck-notify-desktop-unfocused-only nil))
              (agent-shell-deck-test--event shell 'permission-request :request-id 4))
            (should (= (length popups) 3))))))))

(ert-deftest agent-shell-deck-test-desktop-one-popup-per-session ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--with-timers
          (agent-shell-deck-test--event a 'permission-request :request-id 1)
          (agent-shell-deck-test--event a 'error :message "boom")
          (agent-shell-deck-test--event b 'permission-request :request-id 1))
        (should (equal (mapcar #'car (reverse popups)) '(1 1 2)))
        (should-not (plist-get (cdr (car (last popups))) :replaces-id))
        (should (eql (plist-get (cdr (nth 1 popups)) :replaces-id) 1))
        (let ((params (cdr (nth 1 popups))))
          (should (equal (plist-get params :title) (buffer-name a)))
          (should (equal (plist-get params :body) "failed: boom"))
          (should (eq (plist-get params :urgency) 'normal)))))))

(ert-deftest agent-shell-deck-test-desktop-without-service-warns-once ()
  ;; Without a session bus or notification server (SSH, WSL, containers),
  ;; every attempt would fail, and notifications.el would print each
  ;; failure over the echo-area notification.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (warnings nil))
      (agent-shell-deck-test--with-desktop
        (setq service nil)
        (cl-letf (((symbol-function 'display-warning)
                   (lambda (_type message &rest _) (push message warnings))))
          (agent-shell-deck-test--event shell 'error :message "one")
          (agent-shell-deck-test--event shell 'error :message "two"))
        (should-not popups)
        (should (= (length warnings) 1))
        (should (string-match-p "agent-shell-deck-notify-desktop" (car warnings)))))))

(ert-deftest agent-shell-deck-test-desktop-asks-capabilities-once ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--event a 'error :message "one")
        (agent-shell-deck-test--event b 'error :message "two")
        (should (= (length popups) 2))
        (should (= capability-queries 1))))))

(ert-deftest agent-shell-deck-test-desktop-replacement-adds-no-handlers ()
  ;; notifications.el keeps a handler entry per call, and a replacement
  ;; keeps the popup's id, so handlers given again would pile up.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--event shell 'error :message "one")
        (agent-shell-deck-test--event shell 'error :message "two")
        (should (= (length popups) 2))
        (should (eq (car (nth 0 popups)) (car (nth 1 popups))))
        (should (plist-get (cdr (nth 1 popups)) :on-action))
        (should-not (plist-member (cdr (nth 0 popups)) :on-action))
        (should-not (plist-member (cdr (nth 0 popups)) :on-close))))))

(ert-deftest agent-shell-deck-test-desktop-escapes-markup ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--event shell 'error :message "<b>x</b> & y")
        (should (equal (plist-get (cdar popups) :body)
                       "failed: &lt;b&gt;x&lt;/b&gt; &amp; y"))
        ;; A server without markup shows the text as it is.
        (setq capabilities '(:body)
              agent-shell-deck--desktop-capabilities 'unknown)
        (agent-shell-deck-test--event shell 'error :message "<b>x</b> & y")
        (should (equal (plist-get (cdar popups) :body) "failed: <b>x</b> & y"))))))

(ert-deftest agent-shell-deck-test-desktop-closed-when-attention-ends ()
  (agent-shell-deck-test--with-fake
    (let ((answered (agent-shell-deck-test--shell "answered"))
          (acknowledged (agent-shell-deck-test--shell "acknowledged"))
          (killed (agent-shell-deck-test--shell "killed"))
          (waiting (agent-shell-deck-test--shell "waiting")))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--with-timers
          (dolist (shell (list answered killed waiting))
            (agent-shell-deck-test--put shell :status 'blocked)
            (agent-shell-deck-test--event shell 'permission-request :request-id 1))
          (agent-shell-deck-test--event acknowledged 'turn-complete :stop-reason "end_turn")
          (agent-shell-deck--run-update)
          (should-not closed)
          (agent-shell-deck-test--put answered :status 'busy)
          (agent-shell-deck-test--event answered 'permission-response :request-id 1)
          (agent-shell-deck-acknowledge (list acknowledged))
          (kill-buffer killed)
          (agent-shell-deck--run-update)
          ;; Ids follow the order the popups were shown in.
          (should (equal (sort closed #'<) '(1 2 4)))
          (should (equal (mapcar #'car agent-shell-deck--desktop-notifications)
                         (list waiting)))
          (agent-shell-deck-mode -1)
          (should (equal (sort closed #'<) '(1 2 3 4)))
          (should-not agent-shell-deck--desktop-notifications))))))

(ert-deftest agent-shell-deck-test-desktop-failed-popup-not-recorded ()
  ;; notifications.el reports a D-Bus failure itself and returns nil.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-desktop
        (cl-letf (((symbol-function 'notifications-notify) #'ignore))
          (agent-shell-deck-test--event shell 'error :message "boom"))
        (should-not agent-shell-deck--desktop-notifications)
        (agent-shell-deck-acknowledge (list shell))
        (agent-shell-deck--run-update)
        (should-not closed)))))

(ert-deftest agent-shell-deck-test-desktop-dismissed-popup-forgotten ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--event shell 'error :message "one")
        (funcall (plist-get (cdar popups) :on-close) 1 'dismissed)
        (agent-shell-deck-test--event shell 'error :message "two")
        (should-not (plist-get (cdar popups) :replaces-id))
        (should (equal (mapcar #'car popups) '(2 1)))))))

(ert-deftest agent-shell-deck-test-desktop-action-visits-session ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (messages nil))
      (agent-shell-deck-test--with-desktop
        (agent-shell-deck-test--event shell 'error :message "boom")
        (let ((visit (plist-get (cdar popups) :on-action)))
          (save-window-excursion
            (switch-to-buffer "*deck-test-other*")
            ;; Batch Emacs has only the initial frame, which cannot show it.
            (cl-letf (((symbol-function 'message)
                       (lambda (format &rest args) (push (apply #'format format args) messages))))
              (funcall visit 1 "default"))
            (should (string-match-p "No Emacs frame" (car messages)))
            (should-not (eq (window-buffer) shell))
            (cl-letf (((symbol-function 'terminal-name) (lambda (&rest _) "x11"))
                      ((symbol-function 'select-frame-set-input-focus) #'ignore))
              (funcall visit 1 "default"))
            (should (eq (window-buffer) shell))))))))

(ert-deftest agent-shell-deck-test-desktop-in-default-routing-with-dbus-only ()
  ;; `featurep' does not see a let-binding of `features' for built-in
  ;; features, so the build's D-Bus support is faked through it.
  (let ((standard (car (get 'agent-shell-deck-notifiers 'standard-value)))
        (dbus nil))
    (cl-letf (((symbol-function 'featurep)
               (let ((featurep (symbol-function 'featurep)))
                 (lambda (feature &rest args)
                   (if (eq feature 'dbusbind) dbus (apply featurep feature args))))))
      (setq dbus t)
      (let ((notifiers (eval standard t)))
        (should (memq 'agent-shell-deck-notify-desktop (alist-get 'permission notifiers)))
        (should (memq 'agent-shell-deck-notify-desktop (alist-get 'reminder notifiers)))
        (should (equal (alist-get 'unread notifiers) '(agent-shell-deck-notify-echo))))
      (setq dbus nil)
      (should-not (seq-some (lambda (entry) (memq 'agent-shell-deck-notify-desktop entry))
                            (eval standard t))))))

(defmacro agent-shell-deck-test--with-failing-notifier (&rest body)
  "Run BODY with a notifier that signals, recording updates and warnings.
BODY sees `updates', the number of scheduled updates, and `warnings',
the warning texts reported."
  (declare (indent 0))
  `(let ((updates 0)
         (warnings nil)
         (agent-shell-deck-notifiers
          (mapcar (lambda (kind)
                    (list kind (lambda (&rest _) (error "Notifier broke"))))
                  agent-shell-deck-test--kinds)))
     (cl-letf (((symbol-function 'agent-shell-deck--schedule-update)
                (lambda (&rest _) (cl-incf updates)))
               ((symbol-function 'display-warning)
                (lambda (_type message &rest _) (push message warnings))))
       ,@body)))

(ert-deftest agent-shell-deck-test-failing-notifier-keeps-tracking-current ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-failing-notifier
        (with-current-buffer shell
          (setq agent-shell-deck--changed 0))
        (agent-shell-deck-test--event shell 'permission-request :request-id 1)
        (should (time-less-p 0 (agent-shell-deck-session-changed
                                (agent-shell-deck-session shell))))
        (should (= updates 1))
        (should (string-match-p "Notifier broke" (car warnings)))))))

(ert-deftest agent-shell-deck-test-failing-notifier-on-exit-keeps-tracking-current ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (agent-shell-deck-mode t))
      (agent-shell-deck-test--with-failing-notifier
        (agent-shell-deck--on-exit shell)
        (should (eq (agent-shell-deck-test--state shell) 'exited))
        (should (= updates 1))
        (should (string-match-p "Notifier broke" (car warnings)))))))

(ert-deftest agent-shell-deck-test-events-for-killed-buffer-ignored ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (kill-buffer shell)
      (should-not (agent-shell-deck-test--with-recorded
                    (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
                    (agent-shell-deck-test--event shell 'error :message "x"))))))

;;;; Sorting and grouping

(defun agent-shell-deck-test--session (name state &optional root changed)
  "Return a session snapshot NAME in STATE under project ROOT, changed at CHANGED."
  (agent-shell-deck-session--create
   :buffer (get-buffer-create (concat " deck-test-" name))
   :name name
   :directory (or root "/tmp/")
   :location (agent-shell-deck-location--create
              :root root :name (and root (agent-shell-deck--dir-name root)))
   :status (if (memq state '(unread failed)) 'ready state)
   :mark (and (memq state '(unread failed)) state)
   :changed (or changed 0)))

(ert-deftest agent-shell-deck-test-sort-by-urgency-then-age ()
  (let* ((ready (agent-shell-deck-test--session "ready" 'ready))
         (unread-new (agent-shell-deck-test--session "unread-new" 'unread nil 20))
         (unread-old (agent-shell-deck-test--session "unread-old" 'unread nil 10))
         (permission (agent-shell-deck-test--session "permission" 'permission nil 30))
         (working (agent-shell-deck-test--session "working" 'working)))
    (should (equal (mapcar #'agent-shell-deck-session-name
                           (agent-shell-deck-sort-sessions
                            (list ready unread-new working unread-old permission)))
                   '("permission" "unread-old" "unread-new" "working" "ready")))))

(ert-deftest agent-shell-deck-test-grouping ()
  (let* ((groups (agent-shell-deck-dashboard-group
                  (list (agent-shell-deck-test--session "b1" 'ready "/src/beta/")
                        (agent-shell-deck-test--session "loose" 'ready nil)
                        (agent-shell-deck-test--session "a1" 'working "/src/alpha/")
                        (agent-shell-deck-test--session "b2" 'unread "/src/beta/")))))
    ;; Sessions needing attention stay in their project, first.
    (should (equal (mapcar #'car groups) '("/src/alpha/" "/src/beta/" nil)))
    (should (equal (mapcar #'agent-shell-deck-session-name (cdr (nth 1 groups)))
                   '("b2" "b1")))
    (should (equal (agent-shell-deck-dashboard--group-titles groups)
                   '("alpha" "beta" "No project")))))

(ert-deftest agent-shell-deck-test-grouping-ignores-state ()
  ;; Projects keep their order whatever their sessions' states.
  (let ((groups (agent-shell-deck-dashboard-group
                 (list (agent-shell-deck-test--session "z" 'permission "/src/Zeta/")
                       (agent-shell-deck-test--session "a" 'ready "/src/alpha/")))))
    (should (equal (mapcar #'car groups) '("/src/alpha/" "/src/Zeta/")))))

(ert-deftest agent-shell-deck-test-group-titles-disambiguate-same-name ()
  (let ((groups (agent-shell-deck-dashboard-group
                 (list (agent-shell-deck-test--session "x" 'ready "/src/one/app/")
                       (agent-shell-deck-test--session "y" 'ready "/src/two/app/")
                       (agent-shell-deck-test--session "z" 'ready "/src/web/")))))
    (should (equal (agent-shell-deck-dashboard--group-titles groups)
                   '("/src/one/app/" "/src/two/app/" "web")))))

(ert-deftest agent-shell-deck-test-grouping-empty ()
  (should-not (agent-shell-deck-dashboard-group nil)))

(ert-deftest agent-shell-deck-test-session-label ()
  (let ((label (lambda (name project)
                 (substring-no-properties
                  (agent-shell-deck-dashboard--label
                   (agent-shell-deck-session--create
                    :name name :directory "/tmp/"
                    :location (agent-shell-deck-location--create :name project)))))))
    (should (equal (funcall label "Claude Agent @ agent-shell-deck" "agent-shell-deck") "Claude"))
    (should (equal (funcall label "Claude Agent @ agent-shell-deck<2>" "agent-shell-deck")
                   "Claude<2>"))
    (should (equal (funcall label "Claude Code Agent @ my project" "my project") "Claude Code"))
    (should (equal (funcall label "claude-agent @ my-project<3>" "my-project") "claude<3>"))
    (should (equal (funcall label "claude-agent @ my-project" "my-project") "claude"))
    (should (equal (funcall label "invoice export" "x") "invoice export"))
    ;; agent-shell's default format: the session title follows the
    ;; project, and is shown in its own column.
    (should (equal (funcall label "Claude @ agent-shell-deck" "agent-shell-deck") "Claude"))
    (should (equal (funcall label "Claude @ my-project<2>" "my-project") "Claude<2>"))
    (should (equal (funcall label "Claude Code @ my project: Fix flaky tests" "my project")
                   "Claude Code"))
    (should (equal (funcall label "Claude @ proj: Fix: the parser<2>" "proj") "Claude<2>"))
    (should (equal (funcall label "Agent @ x" "x") "Agent"))
    ;; The name says more than the heading: agent-shell named the
    ;; project otherwise (projectile, a worktree), or there is none.
    ;; Only a title is dropped.
    (should (equal (funcall label "Claude Agent @ api" "item") "Claude Agent @ api"))
    (should (equal (funcall label "Claude Agent @ topic<2>" "repo") "Claude Agent @ topic<2>"))
    (should (equal (funcall label "Claude @ topic: Fix flaky tests" "repo") "Claude @ topic"))
    (should (equal (funcall label "Claude @ topic: Fix flaky tests<2>" "repo") "Claude @ topic<2>"))
    (should (equal (funcall label "Claude @ tmp: Fix flaky tests" nil) "Claude @ tmp"))
    (should (equal (funcall label "Claude Agent @ tmp" nil) "Claude Agent @ tmp"))))

;;;; Locations

(defmacro agent-shell-deck-test--with-dir (var &rest body)
  "Bind VAR to a fresh temporary directory during BODY."
  (declare (indent 1))
  `(let ((,var (file-name-as-directory (make-temp-file "deck-loc-" t))))
     (unwind-protect (progn (agent-shell-deck-clear-cache) ,@body)
       (agent-shell-deck-clear-cache)
       (delete-directory ,var t))))

(defun agent-shell-deck-test--write (file contents)
  "Write CONTENTS to FILE, creating directories."
  (make-directory (file-name-directory file) t)
  (with-temp-file file (insert contents)))

(defun agent-shell-deck-test--repo (parent name &optional branch)
  "Create a Git checkout NAME under PARENT on BRANCH; return its directory.
Only the files location detection reads are written."
  (let ((dir (file-name-as-directory (expand-file-name name parent))))
    (agent-shell-deck-test--write (expand-file-name ".git/HEAD" dir)
                                  (concat "ref: refs/heads/" (or branch "main") "\n"))
    dir))

(defun agent-shell-deck-test--linked-worktree (repo tree &optional branch)
  "Make TREE a linked worktree of the checkout REPO, on BRANCH; return TREE.
Only the files location detection reads are written."
  (let ((gitdir (expand-file-name
                 (concat ".git/worktrees/" (file-name-nondirectory (directory-file-name tree)) "/")
                 repo)))
    (agent-shell-deck-test--write (expand-file-name "HEAD" gitdir)
                                  (concat "ref: refs/heads/" (or branch "topic") "\n"))
    (agent-shell-deck-test--write (expand-file-name "commondir" gitdir) "../..\n")
    ;; As Git writes it: no trailing slash.
    (agent-shell-deck-test--write (expand-file-name ".git" tree)
                                  (concat "gitdir: " (directory-file-name gitdir) "\n"))
    tree))

(ert-deftest agent-shell-deck-test-location-main-worktree ()
  (agent-shell-deck-test--with-dir dir
    (let ((repo (expand-file-name "repo/" dir)))
      (agent-shell-deck-test--write (expand-file-name ".git/HEAD" repo) "ref: refs/heads/main\n")
      (make-directory (expand-file-name "sub" repo))
      (let ((location (agent-shell-deck-location (expand-file-name "sub" repo))))
        (should (equal (agent-shell-deck-location-root location) repo))
        (should (equal (agent-shell-deck-location-name location) "repo"))
        (should-not (agent-shell-deck-location-worktree location))
        (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                       "main"))))))

(ert-deftest agent-shell-deck-test-location-linked-worktree ()
  (agent-shell-deck-test--with-dir dir
    (let* ((repo (agent-shell-deck-test--repo dir "repo"))
           (tree (agent-shell-deck-test--linked-worktree
                  repo (expand-file-name "repo-worktrees/topic/" dir))))
      (let ((location (agent-shell-deck-location tree)))
        (should (equal (agent-shell-deck-location-root location) repo))
        (should (equal (agent-shell-deck-location-worktree location) tree))
        (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                       "topic"))))))

(ert-deftest agent-shell-deck-test-location-detached-head ()
  (agent-shell-deck-test--with-dir dir
    (agent-shell-deck-test--write (expand-file-name ".git/HEAD" dir)
                                  "0123456789abcdef0123456789abcdef01234567\n")
    (should (equal (agent-shell-deck--git-branch (expand-file-name ".git" dir)) "0123456"))))

(ert-deftest agent-shell-deck-test-location-reftable-head-unknown ()
  ;; With the reftable backend, HEAD holds this stub for older Git and
  ;; the real HEAD is in the reftable, which is not read.
  (agent-shell-deck-test--with-dir dir
    (agent-shell-deck-test--write (expand-file-name ".git/HEAD" dir)
                                  "ref: refs/heads/.invalid\n")
    (should-not (agent-shell-deck--git-branch (expand-file-name ".git" dir)))))

(ert-deftest agent-shell-deck-test-location-malformed-git-file ()
  (agent-shell-deck-test--with-dir dir
    (agent-shell-deck-test--write (expand-file-name ".git" dir) "garbage")
    (let ((location (agent-shell-deck-location dir)))
      (should-not (agent-shell-deck-location-gitdir location)))))

(ert-deftest agent-shell-deck-test-location-missing-directory ()
  (agent-shell-deck-test--with-dir dir
    (let ((location (agent-shell-deck-location (expand-file-name "gone/" dir))))
      (should (agent-shell-deck-location-p location))
      (should-not (agent-shell-deck-location-gitdir location)))))

(ert-deftest agent-shell-deck-test-location-follows-project-find-functions ()
  ;; A project backend that claims a directory containing repositories,
  ;; as para.el does for its items, decides the grouping root; Git still
  ;; supplies the branch and the worktree.
  (agent-shell-deck-test--with-dir dir
    (let* ((outer (expand-file-name "item/" dir))
           (repo (agent-shell-deck-test--repo outer "repo"))
           (tree (agent-shell-deck-test--linked-worktree
                  repo (expand-file-name "repo-worktrees/topic/" outer)))
           (project-find-functions
            (cons (lambda (d) (when (file-in-directory-p d outer) (cons 'transient outer)))
                  project-find-functions)))
      (let ((location (agent-shell-deck-location repo)))
        (should (equal (agent-shell-deck-location-root location) outer))
        (should (equal (agent-shell-deck-location-name location) "item"))
        (should-not (agent-shell-deck-location-worktree location))
        (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                       "main")))
      (let ((location (agent-shell-deck-location tree)))
        (should (equal (agent-shell-deck-location-root location) outer))
        (should (equal (agent-shell-deck-location-worktree location) tree))
        (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                       "topic"))))))

(ert-deftest agent-shell-deck-test-location-submodule-in-parent ()
  ;; project.el merges a submodule into its parent by default
  ;; (`project-vc-merge-submodules'); the deck groups it there too.
  (agent-shell-deck-test--with-dir dir
    (let* ((super (agent-shell-deck-test--repo dir "super"))
           (sub (expand-file-name "sub/" super)))
      (agent-shell-deck-test--write (expand-file-name ".git/modules/sub/HEAD" super)
                                    "ref: refs/heads/pinned\n")
      (agent-shell-deck-test--write (expand-file-name ".git" sub)
                                    "gitdir: ../.git/modules/sub\n")
      (let ((location (agent-shell-deck-location sub)))
        (should (equal (agent-shell-deck-location-root location) super))
        (should (equal (agent-shell-deck-location-name location) "super"))
        (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                       "pinned"))))))

(ert-deftest agent-shell-deck-test-location-survives-failing-project-backend ()
  ;; Location lookup runs inside every update; a backend in
  ;; `project-find-functions' that signals must not stop them all.
  (agent-shell-deck-test--with-dir dir
    (let ((repo (agent-shell-deck-test--repo dir "repo"))
          (project-find-functions (list (lambda (_) (error "Backend broke"))))
          (warnings nil))
      (cl-letf (((symbol-function 'display-warning)
                 (lambda (_type message &rest _) (push message warnings))))
        (let ((location (agent-shell-deck-location repo)))
          (should-not (agent-shell-deck-location-root location))
          (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                         "main")))
        (agent-shell-deck-location repo))
      (should (= (length warnings) 1))
      (should (string-match-p "Backend broke" (car warnings))))))

(ert-deftest agent-shell-deck-test-location-git-without-project ()
  ;; With Git not a project backend, a checkout is no project, but its
  ;; branch is still shown.
  (agent-shell-deck-test--with-dir dir
    (let ((repo (agent-shell-deck-test--repo dir "repo"))
          (project-find-functions nil))
      (let ((location (agent-shell-deck-location repo)))
        (should-not (agent-shell-deck-location-root location))
        (should (equal (agent-shell-deck--git-branch (agent-shell-deck-location-gitdir location))
                       "main"))))))

;;;; Dashboard rendering

(ert-deftest agent-shell-deck-test-dashboard-renders-groups-and-rows ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "alpha-shell" :model "M1" :title "Fix the bug"))
          (b (agent-shell-deck-test--shell "beta-shell"))
          (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (unwind-protect
          (agent-shell-deck-test--with-frame-width
            (agent-shell-deck-test--event a 'turn-complete :stop-reason "end_turn")
            (agent-shell-deck-test--render dashboard 100)
            (let ((text (buffer-string)))
              (should (string-match-p "^No project (2, 1 needs you)" text))
              (should (string-match-p "alpha-shell.*Fix the bug.*M1" text))
              (should (string-match-p "review" text))
              (should (string-match-p "beta-shell" text)))
            (goto-char (point-min))
            (search-forward "beta-shell")
            (should (eq (tabulated-list-get-id) b))
            (should (eq (agent-shell-deck--session-at-point) b)))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-test-dashboard-empty ()
  (agent-shell-deck-test--with-fake
    (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (unwind-protect
          (with-current-buffer dashboard
            (should (string-match-p "No agent-shell sessions" (buffer-string))))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-test-dashboard-keeps-point-on-session ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a-shell"))
          (b (agent-shell-deck-test--shell "b-shell"))
          (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (ignore a)
      (unwind-protect
          (save-window-excursion
            (switch-to-buffer dashboard)
            (goto-char (point-min))
            (search-forward "b-shell")
            ;; b moves above a, to the top of its group.
            (agent-shell-deck-test--event b 'turn-complete :stop-reason "end_turn")
            (agent-shell-deck-dashboard--print)
            (should (eq (tabulated-list-get-id) b)))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-test-dashboard-unhooks-when-killed ()
  (let ((agent-shell-deck-update-functions nil))
    (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (should (memq #'agent-shell-deck-dashboard--update agent-shell-deck-update-functions))
      (kill-buffer dashboard)
      (should-not (memq #'agent-shell-deck-dashboard--update
                        agent-shell-deck-update-functions)))))

;;;; Commands

(ert-deftest agent-shell-deck-test-next-cycles-attention ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b"))
          (shown nil))
      (agent-shell-deck-test--shell "idle")
      (agent-shell-deck-test--event a 'error :message "x")
      (agent-shell-deck-test--event b 'turn-complete :stop-reason "end_turn")
      (cl-letf (((symbol-function 'agent-shell-deck--show)
                 (lambda (buffer) (push buffer shown) (switch-to-buffer buffer))))
        (save-window-excursion
          (let ((agent-shell-deck-acknowledge-on-visit nil))
            (agent-shell-deck-next)
            (agent-shell-deck-next)
            (agent-shell-deck-next))))
      ;; failed (a) outranks unread (b); the third call wraps around.
      (should (equal (reverse shown) (list a b a))))))

(ert-deftest agent-shell-deck-test-next-goes-on-after-acknowledging ()
  ;; Visiting acknowledges unread sessions, which leave the list; `j'
  ;; goes on from where they were instead of starting over.
  (agent-shell-deck-test--with-fake
    (let ((p (agent-shell-deck-test--shell "p" :status 'blocked))
          (u1 (agent-shell-deck-test--shell "u1"))
          (u2 (agent-shell-deck-test--shell "u2"))
          (shown nil))
      (agent-shell-deck-test--event p 'permission-request :request-id 1)
      (agent-shell-deck-test--event u1 'turn-complete :stop-reason "end_turn")
      (agent-shell-deck-test--event u2 'turn-complete :stop-reason "end_turn")
      (cl-letf (((symbol-function 'agent-shell-deck--show)
                 (lambda (buffer)
                   (push buffer shown)
                   (switch-to-buffer buffer)
                   (agent-shell-deck--acknowledge-selected)))
                ((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (switch-to-buffer "*scratch*")
          (dotimes (_ 4) (agent-shell-deck-next))))
      (should (equal (reverse shown) (list p u1 u2 p))))))

(ert-deftest agent-shell-deck-test-bulk-commands-skip-sessions-killed-meanwhile ()
  ;; A session may be killed while the confirmation is open.
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a" :status 'busy))
          (b (agent-shell-deck-test--shell "b" :status 'busy))
          (interrupted nil)
          (restarted nil)
          (said nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-interrupt)
                 (lambda (buffer &rest _) (push buffer interrupted)))
                ((symbol-function 'y-or-n-p) (lambda (&rest _) (kill-buffer b) t)))
        (agent-shell-deck-interrupt (list a b))
        (should (equal interrupted (list a))))
      (let ((c (agent-shell-deck-test--shell "c")))
        (cl-letf (((symbol-function 'agent-shell-deck-compat-restart)
                   (lambda (buffer &optional _) (push buffer restarted)))
                  ((symbol-function 'y-or-n-p) (lambda (&rest _) (kill-buffer c) t))
                  ((symbol-function 'message)
                   (lambda (format &rest args) (setq said (apply #'format-message format args)))))
          (agent-shell-deck-test--put a :status 'ready)
          (agent-shell-deck-reload (list a c))
          (should (equal restarted (list a)))
          (should (string-match-p "not restarted: c: killed" said)))))))

(ert-deftest agent-shell-deck-test-next-with-nothing-waiting ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--shell "idle")
    (cl-letf (((symbol-function 'agent-shell-deck--show)
               (lambda (_) (error "Should not display"))))
      (agent-shell-deck-next))))

(ert-deftest agent-shell-deck-test-rename-rejects-empty ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (should-error (agent-shell-deck-rename shell "  ") :type 'user-error))))

(ert-deftest agent-shell-deck-test-interrupt-requires-busy ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (should-error (agent-shell-deck-interrupt (list shell)) :type 'user-error))))

(ert-deftest agent-shell-deck-test-kill-asks-first ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) nil)))
        (agent-shell-deck-kill (list shell)))
      (should (buffer-live-p shell))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
        (agent-shell-deck-kill (list shell)))
      (should-not (buffer-live-p shell)))))

(ert-deftest agent-shell-deck-test-read-session-without-sessions ()
  (agent-shell-deck-test--with-fake
    (should-error (agent-shell-deck-read-session "x: ") :type 'user-error)))

;;;; Mode lifecycle

(ert-deftest agent-shell-deck-test-mode-cleans-up ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (global-mode-string nil))
      (agent-shell-deck-mode 1)
      (unwind-protect
          (progn
            (should (memq #'agent-shell-deck--track agent-shell-mode-hook))
            (should (memq #'agent-shell-deck--acknowledge-selected
                          (default-value 'window-buffer-change-functions)))
            (should (memq 'agent-shell-deck-mode-line-format global-mode-string))
            (agent-shell-deck-test--event shell 'error :message "x"))
        (agent-shell-deck-mode -1))
      (should-not (memq #'agent-shell-deck--track agent-shell-mode-hook))
      (should-not (memq #'agent-shell-deck--acknowledge-selected
                        (default-value 'window-buffer-change-functions)))
      (should-not (memq #'agent-shell-deck--acknowledge-selected
                        (default-value 'window-selection-change-functions)))
      (should-not (advice-function-member-p #'agent-shell-deck--acknowledge-selected
                                            after-focus-change-function))
      (should-not (memq 'agent-shell-deck-mode-line-format global-mode-string))
      (should-not agent-shell-deck--update-timer)
      ;; Tracking state is dropped with the subscription.
      (should-not (buffer-local-value 'agent-shell-deck--mark shell))
      (should-not (local-variable-p 'agent-shell-deck--token shell)))))

(ert-deftest agent-shell-deck-test-mode-line-count ()
  (agent-shell-deck-test--with-fake
    (let ((a (agent-shell-deck-test--shell "a"))
          (agent-shell-deck-mode t))
      (agent-shell-deck-test--shell "b")
      (agent-shell-deck--update-mode-line (agent-shell-deck-sessions))
      (should-not agent-shell-deck--mode-line-string)
      (agent-shell-deck-test--event a 'turn-complete :stop-reason "end_turn")
      (agent-shell-deck--update-mode-line (agent-shell-deck-sessions))
      (should (equal (substring-no-properties agent-shell-deck--mode-line-string)
                     " Deck:1")))))

;;;; Regressions from review

(ert-deftest agent-shell-deck-test-display-events-keep-state-time ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
      (let ((since (agent-shell-deck-session-changed (agent-shell-deck-session shell))))
        (sleep-for 0.01)
        (agent-shell-deck-test--event shell 'session-title-changed :title "t")
        (agent-shell-deck-test--event shell 'config-option-update)
        (should (equal (agent-shell-deck-session-changed (agent-shell-deck-session shell))
                       since))))))

(ert-deftest agent-shell-deck-test-read-session-empty-input ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--shell "s")
    (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "")))
      (should-error (agent-shell-deck-read-session "x: ") :type 'user-error))))

(ert-deftest agent-shell-deck-test-read-session-defaults-to-most-urgent ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--shell "idle")
    (let ((urgent (agent-shell-deck-test--shell "urgent")))
      (agent-shell-deck-test--event urgent 'error :message "x")
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt _table _pred _require _initial _hist def) def)))
        (should (eq (agent-shell-deck-read-session "x: ") urgent))))))

(ert-deftest agent-shell-deck-test-no-auto-acknowledge-marks-watched ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (agent-shell-deck-acknowledge-on-visit nil))
      (cl-letf (((symbol-function 'frame-focus-state) (lambda (&rest _) t)))
        (save-window-excursion
          (switch-to-buffer shell)
          (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn")
          (should (eq (agent-shell-deck-test--state shell) 'unread)))))))

(ert-deftest agent-shell-deck-test-error-clears-pending ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'elicitation-request :request-id 1)
      (agent-shell-deck-test--event shell 'error :message "x")
      (should-not (buffer-local-value 'agent-shell-deck--pending shell)))))

(defvar agent-shell-deck-test--mode-line-var "Foo"
  "A variable whose value is a mode-line construct.")

(defun agent-shell-deck-test--mode-line-text (construct)
  "Render mode-line CONSTRUCT as `format-mode-line' does, without %-specs.
`format-mode-line' yields nothing in batch mode; this follows the rules
in (elisp) Mode Line Data, and yields \"*invalid*\" where Emacs does."
  (pcase construct
    ('nil "")
    ((pred stringp) construct)
    ((pred symbolp) (if (eq construct t) ""
                      (agent-shell-deck-test--mode-line-text (symbol-value construct))))
    (`(:eval ,form) (agent-shell-deck-test--mode-line-text (eval form t)))
    (`(,(or (pred stringp) (pred consp)) . ,_)
     (mapconcat #'agent-shell-deck-test--mode-line-text construct ""))
    (`(,(and (pred symbolp) symbol) . ,branches)
     (if (null branches) "*invalid*"
       (agent-shell-deck-test--mode-line-text
        (if (symbol-value symbol) (car branches) (cadr branches)))))))

(ert-deftest agent-shell-deck-test-mode-line-indicator-joins-any-construct ()
  ;; `global-mode-string' may hold any mode-line construct; a list
  ;; starting with a symbol is a conditional, not a sequence.
  (agent-shell-deck-test--with-fake
    (dolist (initial '(nil "Foo" agent-shell-deck-test--mode-line-var
                           ("" "Foo") ((:eval "Foo")) (:eval "Foo")
                           (agent-shell-deck-test--mode-line-var "Foo")))
      (let ((global-mode-string (copy-tree initial))
            (before (agent-shell-deck-test--mode-line-text initial)))
        (agent-shell-deck-mode 1)
        (unwind-protect
            (progn
              (setq agent-shell-deck--mode-line-string " Deck:1")
              (should (equal (agent-shell-deck-test--mode-line-text global-mode-string)
                             (concat before " Deck:1"))))
          (agent-shell-deck-mode -1))
        (should (equal (agent-shell-deck-test--mode-line-text global-mode-string)
                       before))))))

(ert-deftest agent-shell-deck-test-mode-line-option-applies-at-once ()
  ;; Customizing the option while the mode is on shows or hides the
  ;; indicator; with the mode off, no count is computed for it.
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'error :message "x")
      (agent-shell-deck-mode 1)
      (unwind-protect
          (progn
            (customize-set-variable 'agent-shell-deck-mode-line nil)
            (should-not (memq 'agent-shell-deck-mode-line-format global-mode-string))
            (customize-set-variable 'agent-shell-deck-mode-line t)
            (should (memq 'agent-shell-deck-mode-line-format global-mode-string)))
        (customize-set-variable 'agent-shell-deck-mode-line t)
        (agent-shell-deck-mode -1))
      (agent-shell-deck--run-update)
      (should-not agent-shell-deck--mode-line-string))))

(ert-deftest agent-shell-deck-test-mode-reenable-resubscribes ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (subscriptions 0)
          (global-mode-string nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-subscribe)
                 (lambda (&rest _) (cl-incf subscriptions) 'token)))
        (agent-shell-deck-mode 1)
        (agent-shell-deck-mode -1)
        (agent-shell-deck-mode 1)
        (unwind-protect
            (progn
              ;; Tracked once by the fixture; disabling dropped that
              ;; subscription and re-enabling made exactly one new one.
              (should (= subscriptions 1))
              (should (local-variable-p 'agent-shell-deck--token shell)))
          (agent-shell-deck-mode -1))))))

(ert-deftest agent-shell-deck-test-dashboard-heading-line-commands ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (unwind-protect
          (with-current-buffer dashboard
            (goto-char (point-min))
            (should-not (tabulated-list-get-id))
            ;; Single-session commands need a session line ...
            (should-error (agent-shell-deck--session-dwim "x: ") :type 'user-error)
            ;; ... bulk ones act on the project of the heading.
            (let (asked)
              (cl-letf (((symbol-function 'y-or-n-p)
                         (lambda (prompt) (setq asked prompt) nil)))
                (call-interactively #'agent-shell-deck-kill))
              (should (string-match-p "Kill agent session s\\?" asked))
              (should (buffer-live-p shell))))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-test-dashboard-keeps-heading-line ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (let ((a (agent-shell-deck-test--shell "a"))
            (dashboard nil))
        (with-current-buffer a
          (setq default-directory (agent-shell-deck-test--repo dir "alpha")))
        (agent-shell-deck-test--shell "b")
        (agent-shell-deck-test--event a 'error :message "x")
        ;; Lines: "alpha", a, "No project", b.
        (setq dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*"))
        (unwind-protect
            (save-window-excursion
              (switch-to-buffer dashboard)
              (goto-char (point-min))
              (forward-line 2)
              (should-not (tabulated-list-get-id))
              (agent-shell-deck-dashboard--print)
              (should (= (line-number-at-pos) 3))
              (should-not (tabulated-list-get-id)))
          (kill-buffer dashboard))))))

;;;; Layout

(defun agent-shell-deck-test--visible-line ()
  "Return the current line as displayed.
Text covered by a `display' string shows that string, and a display
space aligned to a column pads to it, as `tabulated-list' uses both to
truncate and align columns."
  (let ((pos (pos-bol))
        (end (pos-eol))
        (out ""))
    (while (< pos end)
      (let ((display (get-text-property pos 'display))
            (next (next-single-property-change pos 'display nil end)))
        (setq out (cond ((stringp display) (concat out display))
                        ((and (eq (car-safe display) 'space)
                              (plist-get (cdr display) :align-to))
                         (let ((column (plist-get (cdr display) :align-to)))
                           (concat out (make-string (max 0 (- column (string-width out)))
                                                    ?\s))))
                        (t (concat out (buffer-substring-no-properties pos next))))
              pos next)))
    out))

(defun agent-shell-deck-test--visible-lines (buffer)
  "Return the lines of BUFFER as displayed."
  (with-current-buffer buffer
    (save-excursion
      (goto-char (point-min))
      (let (lines)
        (while (not (eobp))
          (push (agent-shell-deck-test--visible-line) lines)
          (forward-line 1))
        (nreverse lines)))))

(defun agent-shell-deck-test--fleet (dir)
  "Create fake sessions in two projects under DIR; return their buffers.
Names, titles and models are realistic in length."
  (let ((deck (agent-shell-deck-test--repo dir "agent-shell-deck"))
        (billing (agent-shell-deck-test--repo dir "billing-service"
                                              "feature/invoice-export-v2")))
    (mapcar (pcase-lambda (`(,name ,directory . ,plist))
              (let ((buffer (apply #'agent-shell-deck-test--shell name plist)))
                (with-current-buffer buffer
                  (setq default-directory directory))
                buffer))
            `(("Claude Agent @ agent-shell-deck" ,deck :model "claude-opus-5-5"
               :title "Refactor dashboard column layout for narrow windows")
              ("Claude Agent @ agent-shell-deck<2>" ,deck :model "claude-sonnet-5-5"
               :title "Add tests for worktree removal")
              ("Codex Agent @ billing-service" ,billing :model "gpt-5.5-codex"
               :title "Export invoices as CSV")
              ("Claude Agent @ billing-service" ,billing :model "claude-opus-5-5")))))

(defmacro agent-shell-deck-test--with-frame-width (&rest body)
  "Run BODY in the selected window, restoring the frame size afterwards."
  (declare (indent 0))
  `(let ((width (frame-width))
         (height (frame-height)))
     (unwind-protect
         (save-window-excursion
           (delete-other-windows)
           ,@body)
       (set-frame-size (selected-frame) width height))))

(defun agent-shell-deck-test--render (buffer width)
  "Show BUFFER in a frame WIDTH columns wide; return its visible lines."
  (set-frame-size (selected-frame) width 40)
  (switch-to-buffer buffer)
  (agent-shell-deck-dashboard--print)
  (agent-shell-deck-test--visible-lines buffer))

(defun agent-shell-deck-test--header ()
  "Return the column titles of the current buffer's header line.
Read from the header string `tabulated-list' builds, as
`format-mode-line' yields nothing in batch mode."
  (mapconcat (lambda (part) (if (stringp part) (substring-no-properties part) ""))
             (ensure-list header-line-format) ""))

(ert-deftest agent-shell-deck-test-dashboard-point-stays-when-row-goes ()
  ;; Killing or restarting the session at point removes its row; point
  ;; stays on the same line instead of going to the top.
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "Claude<2>")
    (let ((line (line-number-at-pos)))
      (kill-buffer (tabulated-list-get-id))
      (agent-shell-deck-dashboard--print)
      (should (= (line-number-at-pos) line)))))

(ert-deftest agent-shell-deck-test-hidden-dashboard-keeps-window-point ()
  ;; Redrawing erases the buffer, which would send the point a window
  ;; keeps for a dashboard it no longer shows (in another tab, or in
  ;; `window-prev-buffers') to the top.
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "billing-service (")
    (let ((line (line-number-at-pos))
          (switch-to-buffer-preserve-window-point t))
      (switch-to-buffer "*scratch*")
      (agent-shell-deck-test--shell "late")
      (agent-shell-deck-dashboard--update (agent-shell-deck-sessions))
      (switch-to-buffer dashboard)
      (should (= (line-number-at-pos) line))
      ;; Shown again, it catches up (the hook runs at redisplay).
      (agent-shell-deck-dashboard--refit (selected-window))
      (should (string-match-p "late" (buffer-string)))
      (should (looking-at-p ".*billing-service (")))))

(ert-deftest agent-shell-deck-test-layout-fits-window ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (dolist (width '(200 100 80 60 40))
                (let ((lines (agent-shell-deck-test--render dashboard width))
                      (room (window-max-chars-per-line)))
                  (dolist (line lines)
                    (should (<= (string-width line) room)))
                  ;; Instances of one agent stay distinguishable.
                  (should (seq-some (lambda (l) (string-match-p "Claude<2>" l)) lines))
                  ;; The title is visible at every width.
                  (should (seq-some (lambda (l) (string-match-p "Add tests" l)) lines)))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-layout-drops-columns-by-width ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--event (car (agent-shell-deck-test--fleet dir))
                                    'turn-complete :stop-reason "end_turn")
      (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (let ((lines (agent-shell-deck-test--render dashboard 200)))
                (should (string-match-p
                         "State +Session +Title +Branch +Agent +Model +Since"
                         (agent-shell-deck-test--header)))
                ;; The project is in the heading only, not on every row.
                (should (equal (seq-count (lambda (l) (string-match-p "billing-service" l))
                                          lines)
                               1))
                (should (seq-some (lambda (l) (string-match-p
                                               "Refactor dashboard column layout for narrow windows"
                                               l))
                                  lines)))
              (agent-shell-deck-test--render dashboard 100)
              (should (string-match-p "State +Session +Title +Branch +Model +Since"
                                      (agent-shell-deck-test--header)))
              (agent-shell-deck-test--render dashboard 80)
              (should (string-match-p "State +Session +Title +Branch *\\'"
                                      (agent-shell-deck-test--header)))
              (agent-shell-deck-test--render dashboard 60)
              (should (string-match-p "State +Session +Title *\\'"
                                      (agent-shell-deck-test--header)))
              ;; Too narrow for a title column: rows become compact.
              (let ((lines (agent-shell-deck-test--render dashboard 40)))
                (should-not header-line-format)
                (should (seq-some (lambda (l) (string-match-p "\\` \\* Claude +Refactor" l))
                                  lines))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-worktree-marker-survives-truncation ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (let* ((branch "feature/a-branch-name-longer-than-its-column")
             (repo (agent-shell-deck-test--repo dir "repo"))
             (tree (agent-shell-deck-test--linked-worktree
                    repo (expand-file-name "repo-worktrees/topic/" dir) branch))
             (shell (agent-shell-deck-test--shell "s" :title "Work")))
        (with-current-buffer shell
          (setq default-directory tree))
        (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
          (unwind-protect
              (agent-shell-deck-test--with-frame-width
                (let ((lines (agent-shell-deck-test--render dashboard 120)))
                  (should (string-match-p "Branch" (agent-shell-deck-test--header)))
                  (should (seq-some (lambda (l) (string-match-p "Work +⑂ feature/" l))
                                    lines))))
            (kill-buffer dashboard)))))))

(ert-deftest agent-shell-deck-test-layout-follows-window-width ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (agent-shell-deck-test--render dashboard 200)
              (should (string-match-p "Model" (agent-shell-deck-test--header)))
              (set-frame-size (selected-frame) 60 40)
              (agent-shell-deck-dashboard--refit (selected-window))
              (should-not (string-match-p "Model" (agent-shell-deck-test--header))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-heading-counts ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (let* ((fleet (agent-shell-deck-test--fleet dir))
             (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (agent-shell-deck-test--event (nth 2 fleet) 'error :message "Rate limited")
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (let ((lines (agent-shell-deck-test--render dashboard 100)))
                (should (member "agent-shell-deck (2)" lines))
                (should (member "billing-service (2, 1 needs you)" lines)))
              ;; In compact rows the heading is shortened to fit, keeping
              ;; the counts.
              (let ((lines (agent-shell-deck-test--render dashboard 20)))
                (should (seq-some (lambda (l)
                                    (string-match-p
                                     "\\`billing-.*\\(…\\|\\.\\.\\.\\) (2, 1!)\\'" l))
                                  lines))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-layout-tiny-windows ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (dolist (width '(13 11 6))
                (let ((lines (agent-shell-deck-test--render dashboard width))
                      (room (window-max-chars-per-line)))
                  (dolist (line lines)
                    (should (<= (string-width line) room))))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-layout-fits-narrowest-window ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (set-frame-size (selected-frame) 160 40)
              (switch-to-buffer dashboard)
              (let ((other (split-window-right 70)))
                (set-window-buffer other dashboard)
                (agent-shell-deck-dashboard--print)
                (let ((room (min (window-max-chars-per-line)
                                 (window-max-chars-per-line other))))
                  (dolist (line (agent-shell-deck-test--visible-lines dashboard))
                    (should (<= (string-width line) room))))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-layout-no-sessions-header ()
  (agent-shell-deck-test--with-fake
    (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
      (unwind-protect
          (agent-shell-deck-test--with-frame-width
            (agent-shell-deck-test--render dashboard 100)
            (should (string-match-p "State +Session +Title" (agent-shell-deck-test--header))))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-test-sort-survives-layout-changes ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (agent-shell-deck-test--render dashboard 200)
              (setq tabulated-list-sort-key (cons "Model" nil))
              ;; Model is dropped at 60 columns, and comes back at 200.
              (agent-shell-deck-test--render dashboard 60)
              (agent-shell-deck-test--render dashboard 200)
              (should (equal tabulated-list-sort-key (cons "Model" nil)))
              ;; Sorting by name works in the compact layout too.
              (agent-shell-deck-test--render dashboard 40)
              (goto-char (point-min))
              (search-forward "Claude<2>")
              (tabulated-list-sort 1)
              (should (equal (car tabulated-list-sort-key) "Session")))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-heading-plural ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir))
            (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
        (agent-shell-deck-test--event (nth 2 fleet) 'error :message "x")
        (agent-shell-deck-test--event (nth 3 fleet) 'error :message "y")
        (unwind-protect
            (agent-shell-deck-test--with-frame-width
              (should (member "billing-service (2, 2 need you)"
                              (agent-shell-deck-test--render dashboard 100))))
          (kill-buffer dashboard))))))

(ert-deftest agent-shell-deck-test-dashboard-refits-on-window-changes ()
  (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
    (unwind-protect
        (with-current-buffer dashboard
          (should (memq #'agent-shell-deck-dashboard--refit window-size-change-functions))
          (should (memq #'agent-shell-deck-dashboard--refit window-buffer-change-functions))
          ;; Column widths follow the window, so manual widening is off.
          (should (eq (key-binding "{") #'undefined))
          (should (eq (key-binding "}") #'undefined)))
      (kill-buffer dashboard))))

(ert-deftest agent-shell-deck-test-dashboard-refit-spares-replacing-buffer ()
  ;; Since Emacs 31 a buffer's own `window-buffer-change-functions' also
  ;; run for the window it was just removed from, which then shows
  ;; another buffer.  The dashboard must not be printed into that one:
  ;; replacing the dashboard with a new shell erased the shell's prompt.
  (let ((dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*"))
        (other (get-buffer-create " *deck-test-other*")))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer other (insert "shell output"))
          (set-window-buffer (selected-window) other)
          (with-current-buffer dashboard
            (agent-shell-deck-dashboard--refit (selected-window)))
          (should (equal (with-current-buffer other (buffer-string)) "shell output")))
      (kill-buffer dashboard)
      (kill-buffer other))))

;;;; Marks, folding and bulk commands

(defmacro agent-shell-deck-test--with-fleet-dashboard (&rest body)
  "Run BODY with `fleet' bound to fake sessions and `dashboard' shown.
The fleet has two sessions in agent-shell-deck, then two in
billing-service; the dashboard is selected, 100 columns wide."
  (declare (indent 0))
  `(agent-shell-deck-test--with-fake
     (agent-shell-deck-test--with-dir dir
       (let ((fleet (agent-shell-deck-test--fleet dir))
             (dashboard (agent-shell-deck-dashboard-buffer " *deck-test-dashboard*")))
         (ignore fleet)
         (unwind-protect
             (agent-shell-deck-test--with-frame-width
               (agent-shell-deck-test--render dashboard 100)
               (goto-char (point-min))
               ,@body)
           (kill-buffer dashboard))))))

(defun agent-shell-deck-test--goto (text)
  "Move to the start of the first line containing TEXT."
  (goto-char (point-min))
  (search-forward text)
  (forward-line 0))

(defun agent-shell-deck-test--marked-lines ()
  "Return the visible lines of the current buffer that carry a mark tag."
  (seq-filter (lambda (line) (string-prefix-p ">" line))
              (agent-shell-deck-test--visible-lines (current-buffer))))

(ert-deftest agent-shell-deck-test-marks-survive-redraw ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "Claude<2>")
    (agent-shell-deck-dashboard-mark)
    ;; Point moves on, as in Dired.
    (should (string-match-p "billing-service" (agent-shell-deck-test--visible-line)))
    (agent-shell-deck-dashboard--print)
    (should (equal (length (agent-shell-deck-test--marked-lines)) 1))
    (should (string-match-p "Claude<2>" (car (agent-shell-deck-test--marked-lines))))
    (should (equal (agent-shell-deck-dashboard--mode-line) " 1 marked"))
    (agent-shell-deck-test--goto "Claude<2>")
    (agent-shell-deck-dashboard-unmark)
    (should-not (agent-shell-deck-test--marked-lines))))

(ert-deftest agent-shell-deck-test-mark-project-from-heading ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "billing-service (")
    (agent-shell-deck-dashboard-mark)
    (should (equal (length (agent-shell-deck-test--marked-lines)) 2))
    (should (equal (agent-shell-deck--targets "x: ") (list (nth 2 fleet) (nth 3 fleet))))
    (agent-shell-deck-dashboard-unmark-all)
    (should-not (agent-shell-deck-test--marked-lines))
    (should-not agent-shell-deck-dashboard--marked)))

(ert-deftest agent-shell-deck-test-targets-precedence ()
  (agent-shell-deck-test--with-fleet-dashboard
    ;; A session line: that session.
    (agent-shell-deck-test--goto "Codex")
    (should (equal (agent-shell-deck--targets "x: ") (list (nth 2 fleet))))
    ;; A heading: its project.
    (agent-shell-deck-test--goto "agent-shell-deck (")
    (should (equal (agent-shell-deck--targets "x: ") (list (nth 0 fleet) (nth 1 fleet))))
    ;; Marks win wherever point is.
    (agent-shell-deck-test--goto "Codex")
    (agent-shell-deck-dashboard-mark)
    (agent-shell-deck-test--goto "agent-shell-deck (")
    (should (equal (agent-shell-deck--targets "x: ") (list (nth 2 fleet))))
    ;; Killed sessions drop out of the marks.
    (kill-buffer (nth 2 fleet))
    (agent-shell-deck-dashboard--print)
    (should (equal (agent-shell-deck--targets "x: ") (list (nth 0 fleet) (nth 1 fleet))))))

(ert-deftest agent-shell-deck-test-fold-project ()
  (agent-shell-deck-test--with-fleet-dashboard
    ;; From a session line, folding acts on its project and moves to the heading.
    (agent-shell-deck-test--goto "Claude<2>")
    (agent-shell-deck-dashboard-toggle-fold)
    (should (string-prefix-p "agent-shell-deck (2)…" (agent-shell-deck-test--visible-line)))
    (agent-shell-deck-dashboard--print)
    (let ((lines (agent-shell-deck-test--visible-lines (current-buffer))))
      (should-not (seq-some (lambda (l) (string-match-p "Claude<2>" l)) lines))
      (should (seq-some (lambda (l) (string-match-p "Codex" l)) lines)))
    ;; Marking a folded heading marks its hidden sessions.
    (agent-shell-deck-dashboard-mark)
    (should (equal (agent-shell-deck--targets "x: ") (list (nth 0 fleet) (nth 1 fleet))))
    (agent-shell-deck-test--goto "agent-shell-deck (")
    (agent-shell-deck-dashboard-toggle-fold)
    (should (seq-some (lambda (l) (string-match-p "Claude<2>" l))
                      (agent-shell-deck-test--visible-lines (current-buffer))))))

(ert-deftest agent-shell-deck-test-fold-all ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-dashboard-toggle-fold-all)
    (should (equal (agent-shell-deck-test--visible-lines (current-buffer))
                   '("agent-shell-deck (2)…" "billing-service (2)…")))
    (agent-shell-deck-dashboard-toggle-fold-all)
    (should (= (length (agent-shell-deck-test--visible-lines (current-buffer))) 6))
    ;; With some projects open, it folds them all.
    (agent-shell-deck-test--goto "billing-service (")
    (agent-shell-deck-dashboard-toggle-fold)
    (agent-shell-deck-dashboard-toggle-fold-all)
    (should (= (length (agent-shell-deck-test--visible-lines (current-buffer))) 2))))

(ert-deftest agent-shell-deck-test-project-navigation ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "Claude<2>")
    (agent-shell-deck-dashboard-next-project)
    (should (string-prefix-p "billing-service (" (agent-shell-deck-test--visible-line)))
    (should-error (agent-shell-deck-dashboard-next-project) :type 'user-error)
    (agent-shell-deck-test--goto "Codex")
    (agent-shell-deck-dashboard-previous-project)
    (should (string-prefix-p "billing-service (" (agent-shell-deck-test--visible-line)))
    (agent-shell-deck-dashboard-previous-project)
    (should (string-prefix-p "agent-shell-deck (" (agent-shell-deck-test--visible-line)))))

(ert-deftest agent-shell-deck-test-dashboard-keys ()
  (agent-shell-deck-test--with-fleet-dashboard
    (should (eq (key-binding "m") #'agent-shell-deck-dashboard-mark))
    (should (eq (key-binding "u") #'agent-shell-deck-dashboard-unmark))
    (should (eq (key-binding "U") #'agent-shell-deck-dashboard-unmark-all))
    (should (eq (key-binding (kbd "TAB")) #'agent-shell-deck-dashboard-toggle-fold))
    (should (eq (key-binding (kbd "<backtab>")) #'agent-shell-deck-dashboard-toggle-fold-all))
    (should (eq (key-binding (kbd "M-n")) #'agent-shell-deck-dashboard-next-project))
    (should (eq (key-binding (kbd "M-p")) #'agent-shell-deck-dashboard-previous-project))))

(ert-deftest agent-shell-deck-test-bulk-kill-asks-once ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--put (nth 3 fleet) :status 'busy)
    (agent-shell-deck-test--goto "billing-service (")
    (let ((prompts nil))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (p) (push p prompts) nil)))
        (call-interactively #'agent-shell-deck-kill))
      (should (= (length prompts) 1))
      (should (string-match-p "Kill 2 agent sessions (.*Codex.*) (1 working)\\?"
                              (car prompts)))
      (should (buffer-live-p (nth 2 fleet)))
      (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
        (call-interactively #'agent-shell-deck-kill))
      (should-not (buffer-live-p (nth 2 fleet)))
      (should-not (buffer-live-p (nth 3 fleet)))
      (should (buffer-live-p (nth 0 fleet))))))

(ert-deftest agent-shell-deck-test-bulk-interrupt-skips-idle ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--put (nth 0 fleet) :status 'busy)
    (agent-shell-deck-test--put (nth 1 fleet) :status 'blocked)
    (let ((interrupted nil)
          (prompts nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-interrupt)
                 (lambda (buffer &optional no-confirm)
                   (push (cons buffer no-confirm) interrupted)))
                ((symbol-function 'y-or-n-p) (lambda (p) (push p prompts) t)))
        ;; One working session: upstream's own confirmation applies.
        (agent-shell-deck-interrupt (list (nth 0 fleet) (nth 2 fleet)))
        (should (equal interrupted (list (cons (nth 0 fleet) nil))))
        (should-not prompts)
        ;; Several: one confirmation here, none per session.
        (setq interrupted nil)
        (agent-shell-deck-interrupt fleet)
        (should (= (length prompts) 1))
        (should (equal (sort (mapcar #'car interrupted) :key #'buffer-name)
                       (sort (list (nth 0 fleet) (nth 1 fleet)) :key #'buffer-name)))
        (should (seq-every-p #'cdr interrupted))
        (should-error (agent-shell-deck-interrupt (list (nth 2 fleet))) :type 'user-error)))))

(ert-deftest agent-shell-deck-test-bulk-acknowledge ()
  (agent-shell-deck-test--with-fleet-dashboard
    (dolist (shell fleet)
      (agent-shell-deck-test--event shell 'turn-complete :stop-reason "end_turn"))
    (agent-shell-deck-acknowledge (list (nth 0 fleet) (nth 1 fleet)))
    (should (equal (mapcar #'agent-shell-deck-test--state fleet)
                   '(ready ready unread unread)))))

(ert-deftest agent-shell-deck-test-bulk-reload ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--put (nth 0 fleet) :session-id "s0")
    (let ((restarted nil)
          (prompts nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-restart)
                 (lambda (buffer id) (push (cons buffer id) restarted)))
                ((symbol-function 'y-or-n-p) (lambda (p) (push p prompts) nil)))
        ;; Sessions without an id would lose their conversation: one
        ;; question names them; declining restarts nothing.
        (should-error (agent-shell-deck-reload (list (nth 0 fleet) (nth 1 fleet)))
                      :type 'user-error)
        (should-not restarted)
        (should (string-match-p "Claude Agent @ agent-shell-deck<2>" (car prompts)))
        (should (= (length prompts) 1))
        ;; With ids for all, nothing is asked.
        (setq prompts nil)
        (agent-shell-deck-test--put (nth 1 fleet) :session-id "s1")
        (agent-shell-deck-reload (list (nth 0 fleet) (nth 1 fleet)))
        (should-not prompts)
        (should (equal (sort restarted :key #'cdr)
                       (list (cons (nth 0 fleet) "s0") (cons (nth 1 fleet) "s1"))))))))

(ert-deftest agent-shell-deck-test-bulk-reload-skips-busy-and-continues ()
  (agent-shell-deck-test--with-fleet-dashboard
    (dolist (shell fleet)
      (agent-shell-deck-test--put shell :session-id (buffer-name shell)))
    (agent-shell-deck-test--put (nth 1 fleet) :status 'busy)
    (let ((restarted nil)
          (messages nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-restart)
                 (lambda (buffer _id)
                   (when (eq buffer (nth 2 fleet))
                     (user-error "Cancelled"))
                   (push buffer restarted)))
                ((symbol-function 'message)
                 (lambda (format &rest args) (push (apply #'format-message format args) messages))))
        (agent-shell-deck-reload fleet))
      ;; The working session is left alone, a refusal does not stop the
      ;; rest, and the report names both.
      (should (equal (sort restarted :key #'buffer-name)
                     (sort (list (nth 0 fleet) (nth 3 fleet)) :key #'buffer-name)))
      (should (string-match-p "Restarted 2 of 4" (car messages)))
      (should (string-match-p "agent-shell-deck<2>: working" (car messages)))
      (should (string-match-p "Codex Agent @ billing-service: Cancelled" (car messages)))
      ;; The dashboard keeps its window.
      (should (eq (window-buffer) dashboard)))))

(ert-deftest agent-shell-deck-test-marks-survive-sort ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "Codex")
    (agent-shell-deck-dashboard-mark)
    (agent-shell-deck-test--goto "Codex")
    (tabulated-list-sort 1)
    (should (equal (length (agent-shell-deck-test--marked-lines)) 1))))

(ert-deftest agent-shell-deck-test-mark-count-ignores-killed ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "Codex")
    (agent-shell-deck-dashboard-mark)
    (kill-buffer (nth 2 fleet))
    (should-not (agent-shell-deck-dashboard--mode-line))))

;;;; Sending prompts

(defmacro agent-shell-deck-test--with-sending (&rest body)
  "Run BODY with sending faked; `sent' collects (BUFFER . TEXT).
A fake shell's :send-result is what sending returns (default `sent'),
and :send-error makes it signal that reason instead."
  (declare (indent 0))
  `(let ((sent nil)
         (messages nil))
     (cl-letf (((symbol-function 'agent-shell-deck-compat-send)
                (lambda (b text)
                  (when-let* ((err (agent-shell-deck-test--get b :send-error)))
                    (user-error "%s" err))
                  (push (cons b text) sent)
                  (or (agent-shell-deck-test--get b :send-result) 'sent)))
               ((symbol-function 'message)
                (lambda (format &rest args)
                  (push (apply #'format-message format args) messages))))
       ,@body)))

(ert-deftest agent-shell-deck-test-send-one ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-sending
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) (error "Asked"))))
          (agent-shell-deck-send (list shell) "hello"))
        (should (equal sent (list (cons shell "hello"))))
        (should (equal (car messages) "Sent to s"))))))

(ert-deftest agent-shell-deck-test-send-several ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--put (nth 0 fleet) :send-result 'queued)
    (agent-shell-deck-test--put (nth 1 fleet) :send-result 'steered)
    (agent-shell-deck-test--put (nth 2 fleet) :process 'dead)
    (agent-shell-deck-test--put (nth 3 fleet) :send-error "Unsent input at its prompt")
    (cl-letf (((symbol-function 'process-live-p) (lambda (p) (not (eq p 'dead)))))
      (agent-shell-deck-test--with-sending
        (let ((prompts nil))
          (cl-letf (((symbol-function 'y-or-n-p) (lambda (p) (push p prompts) nil)))
            (should-error (agent-shell-deck-send fleet "hello") :type 'user-error))
          (should (= (length prompts) 1))
          (should (string-match-p "Send to 4 agent sessions" (car prompts)))
          (should-not sent))
        (cl-letf (((symbol-function 'y-or-n-p) (lambda (_) t)))
          (agent-shell-deck-send fleet "hello"))
        (should (equal (mapcar #'car sent) (list (nth 1 fleet) (nth 0 fleet))))
        (should (equal (car messages)
                       (concat "Queued for 1 session; steered into 1 turn; skipped 2: "
                               "Codex Agent @ billing-service: Agent exited, "
                               "Claude Agent @ billing-service: Unsent input at its prompt")))))))

(ert-deftest agent-shell-deck-test-send-killed-while-confirming ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--with-sending
      (cl-letf (((symbol-function 'y-or-n-p)
                 (lambda (_) (kill-buffer (nth 0 fleet)) t)))
        (agent-shell-deck-send (list (nth 0 fleet) (nth 1 fleet)) "hello"))
      (should (equal (mapcar #'car sent) (list (nth 1 fleet))))
      (should (string-match-p "\\`Sent to 1 session; skipped 1: Claude Agent @ agent-shell-deck: Session killed\\'"
                              (car messages))))))

(ert-deftest agent-shell-deck-test-send-empty-prompt ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--with-sending
        (should-error (agent-shell-deck-send (list shell) "  \n") :type 'user-error)
        (should-not sent)))))

(ert-deftest agent-shell-deck-test-send-key ()
  (agent-shell-deck-test--with-fleet-dashboard
    (should (eq (key-binding "s") #'agent-shell-deck-send))))

(ert-deftest agent-shell-deck-test-heading-stays-under-point ()
  ;; Point on a heading means its project; an update must not move it to
  ;; a session line, where commands would hit one session elsewhere.
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "billing-service (")
    (let ((new (agent-shell-deck-test--shell "Claude Agent @ agent-shell-deck<3>")))
      (with-current-buffer new
        (setq default-directory (buffer-local-value 'default-directory (nth 0 fleet))))
      (agent-shell-deck-dashboard--print)
      (should (string-prefix-p "billing-service (" (agent-shell-deck-test--visible-line)))
      (kill-buffer new)
      (kill-buffer (nth 0 fleet))
      (agent-shell-deck-dashboard--print)
      (should (string-prefix-p "billing-service (" (agent-shell-deck-test--visible-line))))))

(ert-deftest agent-shell-deck-test-multi-line-detail-one-row ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--event (nth 2 fleet) 'error :message "Overloaded 529\n{\"type\": \"error\"}")
    (agent-shell-deck-dashboard--print)
    (should (= (length (agent-shell-deck-test--visible-lines (current-buffer))) 6))))

(ert-deftest agent-shell-deck-test-detail-shows-first-non-blank-line ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-test--event shell 'error :message "\n  rate limited\nretry later")
      ;; The session is in no project, so its directory follows.
      (should (string-prefix-p
               "rate limited  "
               (agent-shell-deck-dashboard--title (agent-shell-deck-session shell)))))))

(ert-deftest agent-shell-deck-test-title-shows-first-non-blank-line ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s" :title "\n  Fix the parser\ndetails")))
      (let ((session (agent-shell-deck-session shell)))
        (should (equal (agent-shell-deck-dashboard--title session) "Fix the parser"))
        (should (string-suffix-p
                 "  Fix the parser"
                 (funcall (agent-shell-deck--annotate (list session)) (buffer-name shell))))))))

(ert-deftest agent-shell-deck-test-new-session-defaults-to-heading-project ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--goto "billing-service (")
    (should (equal (agent-shell-deck--default-directory)
                   (file-name-as-directory (expand-file-name "billing-service" dir))))))

(defun agent-shell-deck-test--start-reading (key answer)
  "Run KEY in the current buffer, answering the project question with ANSWER.
Return (CHOICES DEFAULT STARTED): the projects offered, the default and
the directory an agent was started in."
  (let ((offered nil)
        (started nil))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &optional _pred _require _initial _hist def &rest _)
                 (setq offered (list (all-completions "" table) def))
                 answer))
              ((symbol-function 'agent-shell-deck-compat-select-config) (lambda (_) 'config))
              ((symbol-function 'agent-shell-deck-compat-start)
               (cl-function (lambda (&key directory &allow-other-keys)
                              (setq started directory)
                              nil))))
      (call-interactively (key-binding key)))
    (append offered (list started))))

(ert-deftest agent-shell-deck-test-new-session-offers-known-projects ()
  ;; Another project is a completion away, the one at point a RET away.
  (agent-shell-deck-test--with-fleet-dashboard
    (let* ((billing (file-name-as-directory (expand-file-name "billing-service" dir)))
           (deck (file-name-as-directory (expand-file-name "agent-shell-deck" dir)))
           (project-list-file (expand-file-name "projects.eld" dir))
           (project--list nil)
           (project-prompter #'project-prompt-project-dir))
      (project-remember-project (project-current nil billing))
      (project-remember-project (project-current nil deck))
      (dolist (key '("c" "C"))
        (agent-shell-deck-test--goto "billing-service (")
        (pcase-let ((`(,choices ,default ,started)
                     (agent-shell-deck-test--start-reading key deck)))
          (should (member deck choices))
          (should (member billing choices))
          (should (equal default billing))
          (should (equal started deck)))))))

(ert-deftest agent-shell-deck-test-sort-keeps-compact-header-off ()
  (agent-shell-deck-test--with-fleet-dashboard
    (agent-shell-deck-test--render dashboard 40)
    (agent-shell-deck-test--goto "Codex")
    (search-forward "Codex")
    (call-interactively (key-binding "S"))
    (should-not header-line-format)))

(ert-deftest agent-shell-deck-test-since-column ()
  (should (equal (agent-shell-deck-dashboard--since nil) ""))
  (should (string-match-p "\\`[0-9][0-9]:[0-9][0-9]\\'"
                          (agent-shell-deck-dashboard--since (current-time))))
  (should (string-match-p "\\`[0-9-]+ [0-9:]+\\'"
                          (agent-shell-deck-dashboard--since (time-subtract nil (* 3 86400))))))

(ert-deftest agent-shell-deck-test-version-check ()
  (let ((warnings nil))
    (cl-letf (((symbol-function 'display-warning)
               (lambda (_type message &rest _) (push message warnings))))
      (let ((agent-shell--version "1.0.10"))
        (should (agent-shell-deck-compat-check-version)))
      (let ((agent-shell--version "1.0.100"))
        (should (agent-shell-deck-compat-check-version)))
      (should-not warnings)
      (let ((agent-shell--version "1.0.9"))
        (should-not (agent-shell-deck-compat-check-version)))
      (should (string-match-p "needs agent-shell 1.0.10 or newer, but 1.0.9" (car warnings))))))

(ert-deftest agent-shell-deck-test-location-cache-pruned ()
  (agent-shell-deck-test--with-fake
    (let ((shell (agent-shell-deck-test--shell "s"))
          (gone (file-name-as-directory (make-temp-file "deck-gone-" t))))
      (unwind-protect
          (progn
            (agent-shell-deck-location gone)
            (should (gethash gone agent-shell-deck--location-cache))
            (agent-shell-deck--run-update)
            (should-not (gethash gone agent-shell-deck--location-cache))
            (should (gethash (file-name-as-directory
                              (expand-file-name (buffer-local-value 'default-directory shell)))
                             agent-shell-deck--location-cache)))
        (delete-directory gone t)))))

(provide 'agent-shell-deck-test)
;;; agent-shell-deck-test.el ends here
