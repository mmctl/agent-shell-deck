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
           (tab-count (length (funcall tab-bar-tabs-function))))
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
         (dolist (name (list agent-shell-deck-workspace--sidebar-name
                             agent-shell-deck-dashboard-buffer-name))
           (when (get-buffer name) (kill-buffer name)))))))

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

(ert-deftest agent-shell-deck-workspace-test-empty-shows-dashboard ()
  (agent-shell-deck-test--with-workspace
    (agent-shell-deck-workspace)
    (should (equal (mapcar #'buffer-name (agent-shell-deck-test--main-buffers))
                   (list agent-shell-deck-dashboard-buffer-name)))))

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
      ;; Adding a shown session does not duplicate it.
      (agent-shell-deck-workspace-add a)
      (should (equal (sort (mapcar #'buffer-name (agent-shell-deck-test--main-buffers)) #'string<)
                     (list (buffer-name a) (buffer-name b)))))))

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
    (let ((dashboard (window-buffer (car (agent-shell-deck-workspace--main-windows))))
          (shell (agent-shell-deck-test--shell "s")))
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

(provide 'agent-shell-deck-workspace-test)
;;; agent-shell-deck-workspace-test.el ends here
