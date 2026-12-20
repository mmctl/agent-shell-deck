;;; agent-shell-deck-workspace-test.el --- Workspace tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Workspace tests run in the batch frame with the compat layer faked
;; (see agent-shell-deck-test.el).  Each test restores the frame's tabs
;; and windows.

;;; Code:

(require 'ert)
(require 'agent-shell-deck-test)
(require 'agent-shell-deck-workspace)

(defmacro agent-shell-deck-test--with-workspace (&rest body)
  "Run BODY with fake sessions, restoring tabs and windows afterwards."
  (declare (indent 0))
  `(agent-shell-deck-test--with-fake
     (let ((tab-bar-mode-was tab-bar-mode)
           (tab-count (length (funcall tab-bar-tabs-function)))
           (frame-size (cons (frame-width) (frame-height))))
       (unwind-protect
           (cl-letf (((symbol-function 'agent-shell-deck--ensure-mode) #'ignore))
             (set-frame-size (selected-frame) 160 50)
             ;; Each test starts in a tab of its own, closed afterwards,
             ;; so window layouts cannot leak between tests.
             (tab-bar-new-tab)
             (delete-other-windows)
             (switch-to-buffer "*scratch*")
             ,@body)
         (while (> (length (funcall tab-bar-tabs-function)) tab-count)
           (tab-bar-close-tab))
         (unless tab-bar-mode-was (tab-bar-mode -1))
         (set-frame-size (selected-frame) (car frame-size) (cdr frame-size))
         (dolist (buffer (buffer-list))
           (when (provided-mode-derived-p (buffer-local-value 'major-mode buffer)
                                          'agent-shell-deck-dashboard-mode)
             (kill-buffer buffer)))))))

(defun agent-shell-deck-test--tab-name ()
  "Return the name of the current tab."
  (alist-get 'name (assq 'current-tab (funcall tab-bar-tabs-function))))

(defmacro agent-shell-deck-test--with-fake-display (&rest body)
  "Run BODY with sessions displayed through `display-buffer' and selected."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'agent-shell-deck-compat-display)
              (lambda (buffer &optional action)
                (select-window (display-buffer buffer action)))))
     ,@body))

(defun agent-shell-deck-test--main-buffers ()
  "Return the buffers shown in the main area, top-left first."
  (mapcar #'window-buffer
          (sort (agent-shell-deck-workspace--main-windows)
                (lambda (a b)
                  (let ((ea (window-edges a)) (eb (window-edges b)))
                    (or (< (nth 1 ea) (nth 1 eb))
                        (and (= (nth 1 ea) (nth 1 eb)) (< (nth 0 ea) (nth 0 eb)))))))))

(ert-deftest agent-shell-deck-workspace-test-create-and-toggle ()
  (agent-shell-deck-test--with-workspace
    (let ((idle (agent-shell-deck-test--shell "idle"))
          (urgent (agent-shell-deck-test--shell "urgent"))
          (origin (alist-get 'name (assq 'current-tab (funcall tab-bar-tabs-function)))))
      (ignore idle)
      (agent-shell-deck-test--event urgent 'permission-request :request-id 1)
      (agent-shell-deck-test--put urgent :status 'blocked)
      (agent-shell-deck-workspace)
      (should (agent-shell-deck-workspace-active-p))
      ;; The most urgent session fills the main area, the sidebar is a
      ;; side window that survives `delete-other-windows'.
      (should (equal (agent-shell-deck-test--main-buffers) (list urgent)))
      (let ((sidebar (agent-shell-deck-workspace--sidebar-window)))
        (should sidebar)
        (should (eq (window-parameter sidebar 'window-side) 'left))
        (should (window-parameter sidebar 'no-delete-other-windows))
        (delete-other-windows (car (agent-shell-deck-workspace--main-windows)))
        (should (window-live-p sidebar)))
      ;; Toggle away and back.
      (agent-shell-deck-workspace)
      (should-not (agent-shell-deck-workspace-active-p))
      (should (equal (alist-get 'name (assq 'current-tab (funcall tab-bar-tabs-function)))
                     origin))
      (agent-shell-deck-workspace)
      (should (agent-shell-deck-workspace-active-p))
      (should (= 1 (seq-count (lambda (tab) (equal (alist-get 'name tab) "Agents"))
                              (funcall tab-bar-tabs-function)))))))

(ert-deftest agent-shell-deck-workspace-test-sidebar-restored ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--shell "s")
    (agent-shell-deck-workspace)
    (agent-shell-deck-workspace-toggle-sidebar)
    (should-not (agent-shell-deck-workspace--sidebar-window))
    (agent-shell-deck-workspace)
    (agent-shell-deck-workspace)
    (should (agent-shell-deck-workspace--sidebar-window))))

(ert-deftest agent-shell-deck-workspace-test-empty-keeps-buffer-and-offers-restore ()
  ;; Without sessions, the sidebar says so; the main area keeps what was
  ;; shown, and the sessions open when Emacs last exited are offered,
  ;; once, when the tab is created.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-workspace)
    (should (equal (mapcar #'buffer-name (agent-shell-deck-test--main-buffers))
                   '("*scratch*")))
    (should (= agent-shell-deck-test--restores 1))
    (agent-shell-deck-workspace)
    (agent-shell-deck-workspace)
    (should (= agent-shell-deck-test--restores 1))))

(ert-deftest agent-shell-deck-workspace-test-restore-not-offered-with-sessions ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--shell "s")
    (agent-shell-deck-workspace)
    (should (= agent-shell-deck-test--restores 0))))

(ert-deftest agent-shell-deck-workspace-test-visit-uses-main-area ()
  (agent-shell-deck-test--with-workspace
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-workspace)
      ;; From the sidebar, the session goes to the main area and is selected.
      (select-window (agent-shell-deck-workspace--sidebar-window))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-display)
                 (lambda (buffer action)
                   (select-window (display-buffer buffer action)))))
        (agent-shell-deck-visit b)
        (should (eq (window-buffer) b))
        (should-not (window-parameter (selected-window) 'window-side))
        (should (= 1 (length (agent-shell-deck-workspace--main-windows))))
        ;; Peeking keeps the sidebar selected.
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (goto-char (point-min))
        (while (not (eq (tabulated-list-get-id) a))
          (forward-line 1))
        (agent-shell-deck-workspace-peek)
        (should (equal (buffer-name) agent-shell-deck-workspace--sidebar-name))
        (should (equal (agent-shell-deck-test--main-buffers) (list a)))))))

(ert-deftest agent-shell-deck-workspace-test-peek-project ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-workspace)
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (agent-shell-deck-test--goto "billing-service (")
        (agent-shell-deck-workspace-peek)
        ;; The project's sessions are tiled; the sidebar stays selected.
        (should (equal (buffer-name) agent-shell-deck-workspace--sidebar-name))
        (should (equal (agent-shell-deck-test--main-buffers)
                       (list (nth 2 fleet) (nth 3 fleet))))))))

(ert-deftest agent-shell-deck-workspace-test-tile-marked ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-workspace)
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (agent-shell-deck-test--goto "Claude<2>")
        (agent-shell-deck-dashboard-mark)
        (agent-shell-deck-test--goto "Codex")
        (agent-shell-deck-dashboard-mark)
        (call-interactively #'agent-shell-deck-workspace-tile)
        (should (equal (agent-shell-deck-test--main-buffers)
                       (list (nth 1 fleet) (nth 2 fleet))))
        (should (eq (window-buffer) (nth 1 fleet)))))))

(ert-deftest agent-shell-deck-workspace-test-no-override-elsewhere ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-workspace)
    (should (agent-shell-deck--display-action))
    (agent-shell-deck-workspace)
    (should-not (agent-shell-deck--display-action))))

(ert-deftest agent-shell-deck-workspace-test-tile ()
  (agent-shell-deck-test--with-workspace
    (let ((buffers (mapcar (lambda (n) (agent-shell-deck-test--shell (format "s%d" n)))
                           '(1 2 3))))
      (agent-shell-deck-workspace)
      (agent-shell-deck-workspace-tile buffers)
      ;; Three sessions: two columns, two rows, filled row by row.
      (should (equal (agent-shell-deck-test--main-buffers) buffers))
      (should (agent-shell-deck-workspace--sidebar-window))
      (should (eq (window-buffer) (car buffers)))
      ;; Back to one.
      (agent-shell-deck-workspace-tile (list (nth 1 buffers)))
      (should (equal (agent-shell-deck-test--main-buffers) (list (nth 1 buffers)))))))

(ert-deftest agent-shell-deck-workspace-test-tile-skips-dead-buffers ()
  (agent-shell-deck-test--with-workspace
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-workspace)
      (kill-buffer b)
      (agent-shell-deck-workspace-tile (list a b))
      (should (equal (agent-shell-deck-test--main-buffers) (list a)))
      (should-error (agent-shell-deck-workspace-tile (list b)) :type 'user-error))))

(ert-deftest agent-shell-deck-workspace-test-add ()
  (agent-shell-deck-test--with-workspace
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-workspace)
      (agent-shell-deck-workspace-tile (list a))
      (agent-shell-deck-workspace-add b)
      (should (equal (agent-shell-deck-test--main-buffers) (list a b)))
      (should (eq (window-buffer) b))
      ;; Adding a shown session selects it, keeping the layout.
      (let ((windows (agent-shell-deck-workspace--main-windows)))
        (agent-shell-deck-workspace-add a)
        (should (equal (agent-shell-deck-workspace--main-windows) windows))
        (should (equal (agent-shell-deck-test--main-buffers) (list a b)))
        (should (eq (window-buffer) a))))))

(ert-deftest agent-shell-deck-workspace-test-add-from-shell-reads ()
  ;; Outside a list, the current shell is already shown, so the command
  ;; reads a session instead, offering only those not shown yet.
  (agent-shell-deck-test--with-workspace
    (let ((a (agent-shell-deck-test--shell "a"))
          (c (agent-shell-deck-test--shell "c"))
          offered)
      (agent-shell-deck-test--shell "b")
      (agent-shell-deck-workspace)
      (agent-shell-deck-workspace-tile (list a))
      (cl-letf (((symbol-function 'completing-read)
                 (lambda (_prompt collection &rest _)
                   (setq offered (all-completions "" collection))
                   "c")))
        (call-interactively #'agent-shell-deck-workspace-add))
      (should (equal (sort offered #'string<) '("b" "c")))
      (should (equal (agent-shell-deck-test--main-buffers) (list a c)))
      (should (eq (window-buffer) c)))))

(ert-deftest agent-shell-deck-workspace-test-add-all-shown ()
  (agent-shell-deck-test--with-workspace
    (let ((a (agent-shell-deck-test--shell "a")))
      (agent-shell-deck-workspace)
      (agent-shell-deck-workspace-tile (list a))
      (should-error (call-interactively #'agent-shell-deck-workspace-add)
                    :type 'user-error))))

(ert-deftest agent-shell-deck-workspace-test-reopen-restores-sidebar ()
  ;; `tab-bar-undo-close-tab' brings a workspace tab back without the
  ;; sidebar its close killed; the workspace command restores it there
  ;; instead of leaving.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--shell "s")
    (agent-shell-deck-workspace)
    (tab-bar-close-tab)
    (tab-bar-undo-close-tab)
    (should (agent-shell-deck-workspace-active-p))
    (should-not (agent-shell-deck-workspace--sidebar-window))
    (agent-shell-deck-workspace)
    (should (agent-shell-deck-workspace-active-p))
    (should (agent-shell-deck-workspace--sidebar-window))))

(ert-deftest agent-shell-deck-workspace-test-toggle-sidebar-needs-workspace ()
  (agent-shell-deck-test--with-workspace
    (should-error (agent-shell-deck-workspace-toggle-sidebar) :type 'user-error)
    (should-not (agent-shell-deck-workspace--sidebar-window))))

(ert-deftest agent-shell-deck-workspace-test-close ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--shell "s")
    (let ((tabs (length (funcall tab-bar-tabs-function))))
      (agent-shell-deck-workspace)
      (agent-shell-deck-workspace-close)
      (should (= (length (funcall tab-bar-tabs-function)) tabs))
      (should-not (agent-shell-deck-workspace--tab))
      (should-not (get-buffer agent-shell-deck-workspace--sidebar-name))
      (should-error (agent-shell-deck-workspace-close) :type 'user-error))))

(ert-deftest agent-shell-deck-test-dashboard-compact ()
  (agent-shell-deck-test--with-fake
    (agent-shell-deck-test--shell "alpha-shell" :model "M1")
    (let ((dashboard (agent-shell-deck-workspace--sidebar-buffer)))
      (unwind-protect
          (with-current-buffer dashboard
            (should (string-match-p "alpha-shell" (buffer-string)))
            (should-not (string-match-p "M1" (buffer-string))))
        (kill-buffer dashboard)))))

(ert-deftest agent-shell-deck-workspace-test-sidebar-readable ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-test--event (nth 2 fleet) 'error :message "Rate limited")
        (agent-shell-deck-workspace)
        (let* ((window (agent-shell-deck-workspace--sidebar-window))
               (room (window-max-chars-per-line window))
               (lines (agent-shell-deck-test--visible-lines (window-buffer window))))
          (dolist (line lines)
            (should (<= (string-width line) room)))
          (should (member "agent-shell-deck (2)" lines))
          (should (member "billing-service (2, 1!)" lines))
          (should (seq-some (lambda (l) (string-match-p "\\`   Claude<2> +Add tests" l))
                            lines))
          (should (seq-some (lambda (l) (string-match-p "\\` x Codex +Rate limited" l))
                            lines)))))))

(ert-deftest agent-shell-deck-test-compact-has-no-header-text ()
  (agent-shell-deck-test--with-fake
    (let ((dashboard (agent-shell-deck-workspace--sidebar-buffer)))
      (unwind-protect
          (with-current-buffer dashboard
            (should-not header-line-format)
            (should (string-prefix-p "No agent-shell sessions" (buffer-string))))
        (kill-buffer dashboard)))))

;;;; Regressions from review

(ert-deftest agent-shell-deck-workspace-test-grid-uses-available-space ()
  (agent-shell-deck-test--with-workspace
    (set-frame-size (selected-frame) 80 24)
    (let ((buffers (mapcar (lambda (n) (agent-shell-deck-test--shell (format "s%d" n)))
                           (number-sequence 1 10))))
      (agent-shell-deck-workspace)
      ;; 4 columns of 3 rows fit in the 48 columns left by the sidebar.
      (agent-shell-deck-workspace-tile buffers)
      (should (equal (agent-shell-deck-test--main-buffers) buffers))
      (let ((widths (seq-uniq (mapcar #'window-total-width
                                      (agent-shell-deck-workspace--main-windows)))))
        (should (<= (- (apply #'max widths) (apply #'min widths)) 1))))))

(ert-deftest agent-shell-deck-workspace-test-tile-too-many-keeps-layout ()
  (agent-shell-deck-test--with-workspace
    (set-frame-size (selected-frame) 80 24)
    (let ((buffers (mapcar (lambda (n) (agent-shell-deck-test--shell (format "s%d" n)))
                           (number-sequence 1 40))))
      (agent-shell-deck-workspace)
      (let ((before (agent-shell-deck-test--main-buffers)))
        (should-error (agent-shell-deck-workspace-tile buffers) :type 'user-error)
        (should (equal (agent-shell-deck-test--main-buffers) before))))))

(ert-deftest agent-shell-deck-workspace-test-open-from-side-window ()
  (agent-shell-deck-test--with-workspace
    (let ((shell (agent-shell-deck-test--shell "s"))
          (tab-bar-new-tab-choice nil))
      (select-window (display-buffer-in-side-window
                      (get-buffer-create "*deck-test-compilation*") '((side . bottom))))
      (agent-shell-deck-workspace)
      (should (agent-shell-deck-workspace-active-p))
      (should (memq shell (agent-shell-deck-test--main-buffers)))
      (should (agent-shell-deck-workspace--sidebar-window))
      (kill-buffer "*deck-test-compilation*"))))

(ert-deftest agent-shell-deck-workspace-test-ignores-user-display-rules ()
  (agent-shell-deck-test--with-workspace
    (let ((shell (agent-shell-deck-test--shell "s"))
          (switch-to-buffer-obey-display-actions t)
          (display-buffer-alist
           `((,(regexp-quote "s") (display-buffer-in-direction)
              (direction . right) (dedicated . agent)))))
      (agent-shell-deck-workspace)
      (should (equal (agent-shell-deck-test--main-buffers) (list shell))))))

(ert-deftest agent-shell-deck-workspace-test-display-beside-dashboard ()
  ;; C-o on the full dashboard in the main area keeps the dashboard.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-workspace)
    (let ((dashboard (agent-shell-deck-dashboard-buffer agent-shell-deck-dashboard-buffer-name))
          (shell (agent-shell-deck-test--shell "s")))
      (set-window-buffer (car (agent-shell-deck-workspace--main-windows)) dashboard)
      (select-window (get-buffer-window dashboard))
      (with-current-buffer dashboard
        (agent-shell-deck-dashboard--print)
        (goto-char (point-min))
        (search-forward "s")
        (agent-shell-deck-dashboard-display))
      (should (eq (window-buffer) dashboard))
      (should (memq shell (agent-shell-deck-test--main-buffers)))
      (should (memq dashboard (agent-shell-deck-test--main-buffers))))))

(ert-deftest agent-shell-deck-workspace-test-skips-dedicated-windows ()
  (agent-shell-deck-test--with-workspace
    (let ((a (agent-shell-deck-test--shell "a"))
          (b (agent-shell-deck-test--shell "b")))
      (agent-shell-deck-workspace)
      (agent-shell-deck-workspace-tile (list a))
      (set-window-dedicated-p (selected-window) t)
      (display-buffer b (agent-shell-deck--display-action))
      (should (memq a (agent-shell-deck-test--main-buffers)))
      (should (memq b (agent-shell-deck-test--main-buffers))))))

(ert-deftest agent-shell-deck-workspace-test-deferred-display-after-leaving ()
  ;; An action captured in the workspace and replayed after switching
  ;; tabs must not take over the other tab's windows.
  (agent-shell-deck-test--with-workspace
    (let ((shell (agent-shell-deck-test--shell "s")))
      (agent-shell-deck-workspace)
      (let ((action (agent-shell-deck--display-action)))
        (agent-shell-deck-workspace)
        (should-not (agent-shell-deck-workspace-display-in-main shell (cdr action)))))))

(ert-deftest agent-shell-deck-workspace-test-plain-tab-close-cleans-up ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--shell "s")
    (agent-shell-deck-workspace)
    (tab-bar-close-tab)
    (should-not (get-buffer agent-shell-deck-workspace--sidebar-name))
    (should-not (memq #'agent-shell-deck-workspace--before-tab-close
                      tab-bar-tab-pre-close-functions))))

(ert-deftest agent-shell-deck-workspace-test-auto-named-tab-is-not-workspace ()
  (agent-shell-deck-test--with-workspace
    (switch-to-buffer (get-buffer-create agent-shell-deck-workspace-tab-name))
    (should-not (agent-shell-deck-workspace-active-p))
    (kill-buffer agent-shell-deck-workspace-tab-name)))

(ert-deftest agent-shell-deck-workspace-test-sidebar-keys-survive-mode-rerun ()
  (agent-shell-deck-test--with-fake
    (with-current-buffer (agent-shell-deck-workspace--sidebar-buffer)
      (unwind-protect
          (progn
            (agent-shell-deck-workspace-sidebar-mode)
            (should (eq (key-binding "T") #'agent-shell-deck-workspace-tile))
            (should (eq (key-binding (kbd "RET")) #'agent-shell-deck-visit)))
        (kill-buffer)))))

;;;; Project workspaces

(ert-deftest agent-shell-deck-workspace-test-project-workspace ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-test--event (nth 3 fleet) 'error :message "x")
        (agent-shell-deck-workspace)
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (agent-shell-deck-test--goto "Codex")
        (should (eq (key-binding "w") #'agent-shell-deck-workspace-project))
        (call-interactively #'agent-shell-deck-workspace-project)
        ;; A tab of its own, showing the project's most urgent session,
        ;; with a sidebar listing that project only.
        (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))
        (should (agent-shell-deck-workspace-active-p))
        (should (equal (agent-shell-deck-test--main-buffers) (list (nth 3 fleet))))
        (let ((lines (agent-shell-deck-test--visible-lines
                      (window-buffer (agent-shell-deck-workspace--sidebar-window)))))
          (should (seq-some (lambda (l) (string-match-p "Codex" l)) lines))
          (should-not (seq-some (lambda (l) (string-match-p "agent-shell-deck" l)) lines)))
        ;; New sessions started from it default to the project.
        (with-current-buffer (window-buffer (agent-shell-deck-workspace--sidebar-window))
          (goto-char (point-min))
          (should (equal (agent-shell-deck--default-directory)
                         (file-name-as-directory (expand-file-name "billing-service" dir)))))
        ;; The global workspace still lists the project, marked as having
        ;; its own tab.
        (agent-shell-deck-workspace)
        (should (equal (agent-shell-deck-test--tab-name) "Agents"))
        (should (member "billing-service (2, 1!) [tab]"
                        (agent-shell-deck-test--visible-lines
                         (window-buffer (agent-shell-deck-workspace--sidebar-window)))))))))

(ert-deftest agent-shell-deck-workspace-test-project-tab-survives-rename ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((root (file-name-as-directory (expand-file-name "billing-service" dir))))
        (agent-shell-deck-workspace-project root)
        (tab-bar-rename-tab "billing")
        (tab-bar-switch-to-recent-tab)
        (let ((tabs (length (funcall tab-bar-tabs-function))))
          (agent-shell-deck-workspace-project root)
          (should (= (length (funcall tab-bar-tabs-function)) tabs))
          (should (equal (agent-shell-deck-test--tab-name) "billing"))
          (should (agent-shell-deck-workspace-active-p)))))))

(ert-deftest agent-shell-deck-workspace-test-routes-to-project-tab ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir))
            (root (file-name-as-directory (expand-file-name "billing-service" dir))))
        (agent-shell-deck-test--with-fake-display
          (agent-shell-deck-workspace-project root)
          (agent-shell-deck-workspace)
          ;; A session of the split-off project switches to its tab ...
          (agent-shell-deck-visit (nth 2 fleet))
          (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))
          (should (eq (window-buffer) (nth 2 fleet)))
          (should-not (window-parameter (selected-window) 'window-side))
          ;; ... from any tab; others go to the current workspace.
          (agent-shell-deck-visit (nth 0 fleet))
          (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))
          (should (eq (window-buffer) (nth 0 fleet)))
          (tab-bar-new-tab)
          (agent-shell-deck-visit (nth 3 fleet))
          (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))
          (should (eq (window-buffer) (nth 3 fleet))))))))

(ert-deftest agent-shell-deck-workspace-test-viewport-display-paths ()
  ;; With agent-shell's viewport preference, every way the workspace
  ;; shows a session shows its viewport.
  (agent-shell-deck-test--with-workspace
    (let* ((agent-shell-prefer-viewport-interaction t)
           (a (agent-shell-deck-test--shell "a"))
           (b (agent-shell-deck-test--shell "b"))
           (c (agent-shell-deck-test--shell "c"))
           (view (lambda (s) (agent-shell-deck-test--get s :viewport))))
      (agent-shell-deck-workspace)
      ;; The first buffer of a new workspace.
      (should (memq (window-buffer (car (agent-shell-deck-workspace--main-windows)))
                    (delq nil (mapcar view (list a b c)))))
      (agent-shell-deck-test--with-fake-display
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (agent-shell-deck-visit b)
        (should (eq (window-buffer) (funcall view b)))
        ;; Peeking.
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (goto-char (point-min))
        (while (not (eq (tabulated-list-get-id) a))
          (forward-line 1))
        (agent-shell-deck-workspace-peek)
        (should (memq (funcall view a) (agent-shell-deck-test--main-buffers))))
      ;; Tiling and adding.
      (agent-shell-deck-workspace-tile (list a b))
      (should (equal (agent-shell-deck-test--main-buffers) (list (funcall view a) (funcall view b))))
      (let ((windows (agent-shell-deck-workspace--main-windows)))
        (agent-shell-deck-workspace-add a)
        (should (equal (agent-shell-deck-workspace--main-windows) windows))
        (should (eq (window-buffer) (funcall view a))))
      (agent-shell-deck-workspace-add c)
      (should (equal (agent-shell-deck-test--main-buffers)
                     (mapcar view (list a b c))))
      (should (eq (window-buffer) (funcall view c))))))

(ert-deftest agent-shell-deck-workspace-test-viewport-routed-by-its-shell ()
  ;; The project's tab is chosen from the shell; the viewport's own
  ;; directory says nothing about the project.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir))
            (root (file-name-as-directory (expand-file-name "billing-service" dir)))
            (agent-shell-prefer-viewport-interaction t))
        (agent-shell-deck-test--with-fake-display
          (agent-shell-deck-workspace-project root)
          (agent-shell-deck-workspace)
          (agent-shell-deck-visit (nth 2 fleet))
          (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))
          (should (eq (window-buffer) (agent-shell-deck-test--get (nth 2 fleet) :viewport))))))))

(ert-deftest agent-shell-deck-workspace-test-project-close-keeps-others ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((root (file-name-as-directory (expand-file-name "billing-service" dir))))
        (agent-shell-deck-workspace)
        (agent-shell-deck-workspace-project root)
        (let ((project-sidebar (window-buffer (agent-shell-deck-workspace--sidebar-window))))
          (agent-shell-deck-workspace-close)
          (should-not (buffer-live-p project-sidebar))
          (should (get-buffer agent-shell-deck-workspace--sidebar-name))
          (should (agent-shell-deck-workspace--tab)))))))

(ert-deftest agent-shell-deck-workspace-test-no-project-has-no-workspace ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--shell "loose")
    (agent-shell-deck-workspace)
    (select-window (agent-shell-deck-workspace--sidebar-window))
    (goto-char (point-min))
    (should-error (call-interactively #'agent-shell-deck-workspace-project)
                  :type 'user-error)))

(ert-deftest agent-shell-deck-workspace-test-plain-tab-keeps-user-action ()
  ;; A project workspace elsewhere does not change how other sessions
  ;; display outside workspaces.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir))
            (agent-shell-display-action '((display-buffer-same-window))))
        (agent-shell-deck-workspace-project
         (file-name-as-directory (expand-file-name "billing-service" dir)))
        (tab-bar-new-tab)
        (delete-other-windows)
        (agent-shell-deck-visit (nth 0 fleet))
        (should (= (length (window-list)) 1))
        (should (eq (window-buffer) (nth 0 fleet)))))))

(ert-deftest agent-shell-deck-workspace-test-unknown-buffer-displays-do-not-switch ()
  ;; Starts and restarts display shells later or several at once; only
  ;; showing a known session switches tabs.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-workspace-project
         (file-name-as-directory (expand-file-name "billing-service" dir)))
        (agent-shell-deck-workspace)
        (let ((display-buffer-overriding-action (agent-shell-deck--display-action)))
          (display-buffer (nth 2 fleet))
          (display-buffer (nth 0 fleet)))
        (should (equal (agent-shell-deck-test--tab-name) "Agents"))))))

(ert-deftest agent-shell-deck-workspace-test-peek-stays-o-routes ()
  ;; Peeking keeps the list selected, so it shows the session here; `o'
  ;; goes to it, so it switches to the project's tab.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-workspace-project
         (file-name-as-directory (expand-file-name "billing-service" dir)))
        (agent-shell-deck-workspace)
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (agent-shell-deck-test--goto "Codex")
        (agent-shell-deck-workspace-peek)
        (should (equal (agent-shell-deck-test--tab-name) "Agents"))
        (should (equal (buffer-name) agent-shell-deck-workspace--sidebar-name))
        (should (memq (nth 2 fleet) (agent-shell-deck-test--main-buffers)))
        (agent-shell-deck-dashboard-display)
        (should (equal (agent-shell-deck-test--tab-name) "Agents"))
        (should (equal (buffer-name) agent-shell-deck-workspace--sidebar-name))
        (agent-shell-deck-dashboard-visit-other-window)
        (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))
        (should (eq (window-buffer) (nth 2 fleet)))))))

(ert-deftest agent-shell-deck-workspace-test-routing-beats-user-rules ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir))
            (display-buffer-alist
             `((,(regexp-quote "Agent @") (display-buffer-in-direction)
                (direction . right) (dedicated . agent)))))
        (agent-shell-deck-workspace-project
         (file-name-as-directory (expand-file-name "billing-service" dir)))
        (agent-shell-deck-workspace)
        (agent-shell-deck-visit (nth 2 fleet))
        (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service"))))))

(ert-deftest agent-shell-deck-workspace-test-urgent-tiles-in-project ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((fleet (agent-shell-deck-test--fleet dir)))
        (agent-shell-deck-workspace-project
         (file-name-as-directory (expand-file-name "billing-service" dir)))
        (select-window (agent-shell-deck-workspace--sidebar-window))
        (let ((current-prefix-arg 2))
          (call-interactively #'agent-shell-deck-workspace-tile))
        (should (equal (sort (agent-shell-deck-test--main-buffers) :key #'buffer-name)
                       (sort (list (nth 2 fleet) (nth 3 fleet)) :key #'buffer-name)))))))

(ert-deftest agent-shell-deck-workspace-test-sidebar-buffer-in-main-window ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((root (file-name-as-directory (expand-file-name "billing-service" dir))))
        (agent-shell-deck-workspace)
        (agent-shell-deck-workspace-project root)
        ;; The list of all sessions, shown in an ordinary window, is not
        ;; this tab's sidebar.
        (set-window-buffer (car (agent-shell-deck-workspace--main-windows))
                           (agent-shell-deck-workspace--sidebar-buffer 'all))
        (agent-shell-deck-workspace)
        (agent-shell-deck-workspace-project root)
        (should (= (length (agent-shell-deck-workspace--main-windows)) 1))
        (should (window-parameter (agent-shell-deck-workspace--sidebar-window) 'window-side))))))

(ert-deftest agent-shell-deck-workspace-test-project-root-normalized ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (agent-shell-deck-workspace-project (expand-file-name "billing-service" dir))
      (should (seq-some (lambda (l) (string-match-p "Codex" l))
                        (agent-shell-deck-test--visible-lines
                         (window-buffer (agent-shell-deck-workspace--sidebar-window))))))))

;;;; project.el

(defmacro agent-shell-deck-test--without-prompts (&rest body)
  "Run BODY, failing if it reads a project or an agent."
  (declare (indent 0))
  `(cl-letf (((symbol-function 'completing-read)
              (lambda (prompt &rest _) (error "Unexpected prompt: %s" prompt)))
             ((symbol-function 'agent-shell-deck-compat-select-config)
              (lambda (prompt) (error "Unexpected prompt: %s" prompt))))
     ,@body))

(defmacro agent-shell-deck-test--with-project-switch (dir &rest body)
  "Run BODY with `agent-shell-deck-workspace-project' as the command of
`project-switch-project', keeping the project list in DIR."
  (declare (indent 1))
  `(let ((project-list-file (expand-file-name "projects.eld" ,dir))
         (project-switch-commands #'agent-shell-deck-workspace-project))
     ,@body))

(defmacro agent-shell-deck-test--recording-starts (var &rest body)
  "Run BODY with agent starts faked and recorded in VAR, oldest first.
Each record is (DIRECTORY CONFIG RESUME TAB-NAME); the agent is chosen
as `mock'.  Reading a project fails."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'completing-read)
              (lambda (prompt &rest _) (error "Unexpected prompt: %s" prompt)))
             ((symbol-function 'agent-shell-deck-compat-select-config)
              (lambda (_prompt) 'mock))
             ((symbol-function 'agent-shell-deck-compat-start)
              (cl-function
               (lambda (&key directory config resume)
                 (setq ,var (append ,var (list (list directory config resume
                                                     (agent-shell-deck-test--tab-name)))))
                 (agent-shell-deck-test--shell "started")))))
     ,@body))

(defun agent-shell-deck-test--tab-count ()
  "Return the number of tabs in the selected frame."
  (length (funcall tab-bar-tabs-function)))

(ert-deftest agent-shell-deck-workspace-test-project-of-current-buffer ()
  ;; Inside a project, its workspace opens without asking.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (with-temp-buffer
        (setq default-directory (expand-file-name "billing-service/src/" dir))
        (make-directory default-directory t)
        (agent-shell-deck-test--without-prompts
          (call-interactively #'agent-shell-deck-workspace-project)))
      (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service")))))

(ert-deftest agent-shell-deck-workspace-test-project-from-switch-project ()
  ;; As the command of C-x p p, it opens the project chosen there, not
  ;; that of the current buffer.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (agent-shell-deck-test--with-project-switch dir
        (with-temp-buffer
          (setq default-directory (expand-file-name "agent-shell-deck/" dir))
          (agent-shell-deck-test--without-prompts
            (project-switch-project (expand-file-name "billing-service/" dir)))))
      (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service")))))

(ert-deftest agent-shell-deck-workspace-test-project-switch-beats-point ()
  ;; C-x p p from a session list opens the project chosen there, not the
  ;; one at point.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (agent-shell-deck-workspace)
      (select-window (agent-shell-deck-workspace--sidebar-window))
      (agent-shell-deck-test--goto "Claude<2>")
      (agent-shell-deck-test--with-project-switch dir
        (agent-shell-deck-test--without-prompts
          (project-switch-project (expand-file-name "billing-service/" dir))))
      (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service")))))

(ert-deftest agent-shell-deck-workspace-test-project-prefix-reads ()
  ;; With a prefix argument, read the project even inside one.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (with-temp-buffer
        (setq default-directory (expand-file-name "agent-shell-deck/" dir))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt choices &rest _)
                     (seq-find (lambda (choice) (string-prefix-p "billing-service" choice))
                               (mapcar #'car choices)))))
          (let ((current-prefix-arg '(4)))
            (call-interactively #'agent-shell-deck-workspace-project))))
      (should (equal (agent-shell-deck-test--tab-name) "Agents: billing-service")))))

(ert-deftest agent-shell-deck-workspace-test-project-empty-list-reads ()
  ;; In a session list with no project at point (an empty one), read a
  ;; project rather than use the list's own directory, which says
  ;; nothing about what is shown.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-workspace)
      (select-window (agent-shell-deck-workspace--sidebar-window))
      (setq default-directory (agent-shell-deck-test--repo dir "empty"))
      (agent-shell-deck-test--without-prompts
        (should (equal (cadr (should-error (call-interactively
                                            #'agent-shell-deck-workspace-project)
                                           :type 'user-error))
                       "No agent-shell sessions in any project")))
      (should (equal (agent-shell-deck-test--tab-name) "Agents")))))

(ert-deftest agent-shell-deck-workspace-test-project-of-linked-worktree ()
  ;; A linked worktree opens the workspace of its repository, which
  ;; lists the sessions of all its worktrees.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let* ((repo (agent-shell-deck-test--repo dir "repo"))
             (tree (agent-shell-deck-test--linked-worktree
                    repo (expand-file-name "repo-worktrees/topic/" dir))))
        (with-current-buffer (agent-shell-deck-test--shell "s")
          (setq default-directory repo))
        (with-temp-buffer
          (setq default-directory tree)
          (agent-shell-deck-test--without-prompts
            (call-interactively #'agent-shell-deck-workspace-project)))
        (should (equal (agent-shell-deck-workspace--current-scope) repo))))))

(ert-deftest agent-shell-deck-workspace-test-project-remote-switch ()
  ;; A remote project chosen with C-x p p has no workspace; nothing is
  ;; probed and no tab is created.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((tabs (agent-shell-deck-test--tab-count)))
        (with-temp-buffer
          (setq-local project-current-directory-override "/ssh:deck-test-nohost:/x/")
          (agent-shell-deck-test--without-prompts
            (should (string-match-p
                     "/ssh:deck-test-nohost:/x/: not in a local project"
                     (cadr (should-error (call-interactively
                                          #'agent-shell-deck-workspace-project)
                                         :type 'user-error))))))
        (should (= (agent-shell-deck-test--tab-count) tabs))))))

(ert-deftest agent-shell-deck-workspace-test-project-without-sessions-starts-agent ()
  ;; Switching to the workspace of a project without sessions asks for
  ;; an agent and starts it in the project, in the new tab.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (agent-shell-deck-test--fleet dir)
      (let ((empty (agent-shell-deck-test--repo dir "empty"))
            (starts nil))
        (agent-shell-deck-test--recording-starts starts
          (agent-shell-deck-test--with-project-switch dir
            (project-switch-project empty)))
        (should (equal starts (list (list empty 'mock nil "Agents: empty"))))))))

(ert-deftest agent-shell-deck-workspace-test-project-worktree-starts-agent-there ()
  ;; An agent for a linked worktree without sessions starts in the
  ;; worktree, where agent-shell would start it; the workspace is the
  ;; repository's.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let* ((repo (agent-shell-deck-test--repo dir "repo"))
             (tree (agent-shell-deck-test--linked-worktree
                    repo (expand-file-name "repo-worktrees/topic/" dir)))
             (starts nil))
        (agent-shell-deck-test--recording-starts starts
          (agent-shell-deck-test--with-project-switch dir
            (project-switch-project tree)))
        (should (equal starts (list (list tree 'mock nil "Agents: repo"))))
        (should (equal (agent-shell-deck-workspace--current-scope) repo))))))

(ert-deftest agent-shell-deck-workspace-test-project-submodule-opens-parent ()
  ;; project.el merges a submodule into its parent project by default,
  ;; and the deck follows: the submodule opens the parent's workspace,
  ;; and an agent for it starts in the parent.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let* ((super (agent-shell-deck-test--repo dir "super"))
             (sub (expand-file-name "sub/" super))
             (starts nil))
        (agent-shell-deck-test--write (expand-file-name ".git/modules/sub/HEAD" super)
                                      "ref: refs/heads/main\n")
        (agent-shell-deck-test--write (expand-file-name ".git" sub)
                                      "gitdir: ../.git/modules/sub\n")
        (agent-shell-deck-test--recording-starts starts
          (agent-shell-deck-test--with-project-switch dir
            (project-switch-project sub)))
        (should (equal (agent-shell-deck-workspace--current-scope) super))
        (should (equal (mapcar #'car starts) (list super)))))))

(ert-deftest agent-shell-deck-workspace-test-project-claimed-by-backend ()
  ;; A project backend claiming a directory with a nested repository,
  ;; as para.el does for its items, makes the repository open that
  ;; project's workspace, where an agent for it starts.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let* ((outer (expand-file-name "item/" dir))
             (repo (agent-shell-deck-test--repo outer "repo"))
             (project-find-functions
              (cons (lambda (d) (when (file-in-directory-p d outer) (cons 'transient outer)))
                    project-find-functions))
             (starts nil))
        (agent-shell-deck-test--recording-starts starts
          (agent-shell-deck-test--with-project-switch dir
            (project-switch-project repo)))
        (should (equal (agent-shell-deck-workspace--current-scope) outer))
        (should (equal (mapcar #'car starts) (list outer)))))))

(ert-deftest agent-shell-deck-workspace-test-project-sidebar-without-sessions-switches-back ()
  ;; The sidebar of a project without sessions has nothing at point, but
  ;; it is that project's: the command switches back without asking.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((empty (agent-shell-deck-test--repo dir "empty")))
        (agent-shell-deck-test--without-prompts
          (agent-shell-deck-workspace-project empty)
          (select-window (agent-shell-deck-workspace--sidebar-window))
          (call-interactively #'agent-shell-deck-workspace-project))
        (should-not (agent-shell-deck-workspace-active-p))))))

(ert-deftest agent-shell-deck-workspace-test-project-quit-agent-prompt ()
  ;; Quitting the agent prompt leaves no tab behind.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((empty (agent-shell-deck-test--repo dir "empty"))
            (tabs (agent-shell-deck-test--tab-count)))
        (cl-letf (((symbol-function 'agent-shell-deck-compat-select-config)
                   (lambda (_prompt) (signal 'quit nil))))
          (with-temp-buffer
            (setq default-directory empty)
            (should (eq (condition-case nil
                            (call-interactively #'agent-shell-deck-workspace-project)
                          (quit 'quit))
                        'quit))))
        (should (= (agent-shell-deck-test--tab-count) tabs))))))

(ert-deftest agent-shell-deck-workspace-test-project-without-sessions-no-prompt ()
  ;; Called from Lisp, the workspace of a project without sessions opens
  ;; without asking; run again from its tab, the command switches back
  ;; without asking either.
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-test--with-dir dir
      (let ((empty (agent-shell-deck-test--repo dir "empty")))
        (agent-shell-deck-test--without-prompts
          (agent-shell-deck-workspace-project empty)
          (should (equal (agent-shell-deck-test--tab-name) "Agents: empty"))
          (with-temp-buffer
            (setq default-directory empty)
            (call-interactively #'agent-shell-deck-workspace-project))
          (should-not (agent-shell-deck-workspace-active-p)))))))

(provide 'agent-shell-deck-workspace-test)
;;; agent-shell-deck-workspace-test.el ends here
