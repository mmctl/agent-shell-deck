;;; agent-shell-deck-worktree-test.el --- Worktree tests -*- lexical-binding: t; -*-

;;; Commentary:

;; Worktree tests run real git against temporary repositories.  Only the
;; agent start (the agent-shell boundary) is faked.

;;; Code:

(require 'ert)
(require 'agent-shell-deck-test)
(require 'agent-shell-deck-worktree)

(defmacro agent-shell-deck-test--with-repo (var &rest body)
  "Bind VAR to a temporary Git repository with one commit, run BODY."
  (declare (indent 1))
  `(progn
     (skip-unless (executable-find "git"))
     (let* ((base (file-name-as-directory (make-temp-file "deck-git-" t)))
            (,var (file-name-as-directory (expand-file-name "repo" base)))
            (process-environment
             (append '("GIT_AUTHOR_NAME=Test" "GIT_AUTHOR_EMAIL=test@example.invalid"
                       "GIT_COMMITTER_NAME=Test" "GIT_COMMITTER_EMAIL=test@example.invalid"
                       "GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1"
                       "GIT_DIR" "GIT_WORK_TREE")
                     process-environment)))
       (unwind-protect
           (progn
             (make-directory ,var)
             (agent-shell-deck-worktree--git-ok ,var "init" "-q" "-b" "main")
             (with-temp-file (expand-file-name "file.txt" ,var) (insert "one\n"))
             (agent-shell-deck-worktree--git-ok ,var "add" "file.txt")
             (agent-shell-deck-worktree--git-ok ,var "commit" "-q" "-m" "init")
             (agent-shell-deck-clear-cache)
             ,@body)
         (agent-shell-deck-clear-cache)
         ;; Removing a worktree schedules an update of the views.
         (when agent-shell-deck--update-timer
           (cancel-timer agent-shell-deck--update-timer)
           (setq agent-shell-deck--update-timer nil))
         (delete-directory base t)))))

(defun agent-shell-deck-test--branch-exists-p (root branch)
  "Return non-nil if BRANCH exists in the repository at ROOT."
  (member branch (agent-shell-deck-worktree--branches root)))

(ert-deftest agent-shell-deck-worktree-test-add-args ()
  (should (equal (agent-shell-deck-worktree-add-args "/w/x/" "topic" "main")
                 '("worktree" "add" "-b" "topic" "--end-of-options" "/w/x/" "main")))
  (should (equal (agent-shell-deck-worktree-add-args "/w/x/" "topic")
                 '("worktree" "add" "--end-of-options" "/w/x/" "topic"))))

(ert-deftest agent-shell-deck-worktree-test-locations ()
  (should (equal (agent-shell-deck-worktree-sibling-location "/src/proj/" "feat/x y")
                 "/src/proj-worktrees/feat-x-y/"))
  (should (equal (agent-shell-deck-worktree-inside-location "/src/proj/" "topic")
                 "/src/proj/.agent-shell/worktrees/topic/")))

(ert-deftest agent-shell-deck-worktree-test-new-branch-and-session ()
  (agent-shell-deck-test--with-repo repo
    (let* ((path (agent-shell-deck-worktree-sibling-location repo "topic"))
           (started nil))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-start)
                 (lambda (&rest args) (setq started args) nil))
                ((symbol-function 'agent-shell-deck--ensure-mode) #'ignore))
        (agent-shell-deck-worktree-new repo "topic" "main" path 'config))
      (should (file-exists-p (expand-file-name "file.txt" path)))
      (should (equal (plist-get started :directory) path))
      (should (eq (plist-get started :config) 'config))
      ;; The session's location links the worktree to its repository.
      (let ((location (agent-shell-deck-location path)))
        (should (file-equal-p (agent-shell-deck-location-root location) repo))
        (should (file-equal-p (agent-shell-deck-location-worktree location) path))
        (should (equal (agent-shell-deck--git-branch
                        (agent-shell-deck-location-gitdir location))
                       "topic"))))))

(ert-deftest agent-shell-deck-worktree-test-existing-branch ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-worktree--git-ok repo "branch" "existing")
    (let ((path (agent-shell-deck-worktree-create
                 repo "existing" (agent-shell-deck-worktree-sibling-location repo "existing"))))
      (should (file-exists-p (expand-file-name "file.txt" path))))))

(ert-deftest agent-shell-deck-worktree-test-branch-checked-out-elsewhere ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-sibling-location repo "main")))
      (should-error (agent-shell-deck-worktree-create repo "main" path) :type 'user-error)
      (should-not (file-exists-p path)))))

(ert-deftest agent-shell-deck-worktree-test-new-branch-name-taken ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-worktree--git-ok repo "branch" "taken")
    (let ((path (agent-shell-deck-worktree-sibling-location repo "taken")))
      (should-error (agent-shell-deck-worktree-create repo "taken" path "main")
                    :type 'user-error)
      (should-not (file-exists-p path)))))

(ert-deftest agent-shell-deck-worktree-test-invalid-branch-name ()
  (agent-shell-deck-test--with-repo repo
    (should-error (agent-shell-deck-worktree-create
                   repo "bad..name" (agent-shell-deck-worktree-sibling-location repo "x") "main")
                  :type 'user-error)))

(ert-deftest agent-shell-deck-worktree-test-existing-path ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-sibling-location repo "topic")))
      (make-directory path t)
      (should-error (agent-shell-deck-worktree-create repo "topic" path "main")
                    :type 'user-error)
      (should-not (agent-shell-deck-test--branch-exists-p repo "topic")))))

(ert-deftest agent-shell-deck-worktree-test-not-a-repository ()
  (let ((dir (make-temp-file "deck-nogit-" t)))
    (unwind-protect
        (should-error (agent-shell-deck-worktree--main-root dir) :type 'user-error)
      (delete-directory dir t))))

(ert-deftest agent-shell-deck-worktree-test-main-root-from-linked ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-create
                 repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main")))
      (should (file-equal-p (agent-shell-deck-worktree--main-root path) repo))
      (should (equal (length (agent-shell-deck-worktree--worktrees repo)) 2)))))

(ert-deftest agent-shell-deck-worktree-test-remove-clean-keeps-branch ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let ((path (agent-shell-deck-worktree-create
                   repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main")))
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
          (agent-shell-deck-worktree-remove path))
        (should-not (file-exists-p path))
        (should (agent-shell-deck-test--branch-exists-p repo "topic"))))))

(ert-deftest agent-shell-deck-worktree-test-remove-dirty-refused ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let ((path (agent-shell-deck-worktree-create
                   repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main")))
        (with-temp-file (expand-file-name "file.txt" path) (insert "changed\n"))
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
          (should-error (agent-shell-deck-worktree-remove path) :type 'user-error))
        (should (equal (with-temp-buffer
                         (insert-file-contents (expand-file-name "file.txt" path))
                         (buffer-string))
                       "changed\n"))))))

(defmacro agent-shell-deck-test--with-doomed-worktree (vars &rest body)
  "Bind VARS (REPO PATH SHELL) to a repository, a linked worktree of it
and a fake session in that worktree, then run BODY."
  (declare (indent 1))
  (pcase-let ((`(,repo ,path ,shell) vars))
    `(agent-shell-deck-test--with-repo ,repo
       (agent-shell-deck-test--with-fake
         (let* ((,path (agent-shell-deck-worktree-create
                        ,repo "topic" (agent-shell-deck-worktree-sibling-location ,repo "topic")
                        "main"))
                (,shell (agent-shell-deck-test--shell "s")))
           (with-current-buffer ,shell (setq default-directory ,path))
           ,@body)))))

(defun agent-shell-deck-test--refuses-removal (path shell)
  "Assert that removing the worktree at PATH is refused, keeping SHELL.
The refusal must come before the confirmation, which is never asked."
  (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (error "Should not ask"))))
    (should-error (agent-shell-deck-worktree-remove path) :type 'user-error))
  (should (buffer-live-p shell))
  (should (file-directory-p path)))

(ert-deftest agent-shell-deck-worktree-test-remove-keeps-ignored-transcripts ()
  ;; agent-shell excludes .agent-shell/ through .git/info/exclude, which
  ;; every linked worktree shares, so transcripts are ignored files.
  (agent-shell-deck-test--with-doomed-worktree (repo path shell)
    (with-temp-file (expand-file-name ".git/info/exclude" repo) (insert "/.agent-shell/\n"))
    (make-directory (expand-file-name ".agent-shell/transcripts" path) t)
    (with-temp-file (expand-file-name ".agent-shell/transcripts/t.md" path) (insert "x"))
    (agent-shell-deck-test--refuses-removal path shell)
    (should (file-exists-p (expand-file-name ".agent-shell/transcripts/t.md" path)))))

(ert-deftest agent-shell-deck-worktree-test-remove-sees-untracked-despite-config ()
  (agent-shell-deck-test--with-doomed-worktree (repo path shell)
    (agent-shell-deck-worktree--git-ok repo "config" "status.showUntrackedFiles" "no")
    (with-temp-file (expand-file-name "notes.txt" path) (insert "x"))
    (agent-shell-deck-test--refuses-removal path shell)
    (should (file-exists-p (expand-file-name "notes.txt" path)))))

(ert-deftest agent-shell-deck-worktree-test-remove-locked-refused-first ()
  ;; Git refuses a locked worktree; the sessions must not be killed first.
  (agent-shell-deck-test--with-doomed-worktree (repo path shell)
    (agent-shell-deck-worktree--git-ok repo "worktree" "lock" path)
    (agent-shell-deck-test--refuses-removal path shell)))

(ert-deftest agent-shell-deck-worktree-test-remove-with-submodule-refused-first ()
  ;; Git refuses a worktree containing submodules; as above.
  (agent-shell-deck-test--with-doomed-worktree (repo path shell)
    (agent-shell-deck-worktree--git-ok
     path "update-index" "--add" "--cacheinfo"
     (concat "160000," (agent-shell-deck-worktree--git-ok repo "rev-parse" "HEAD") ",sub"))
    (agent-shell-deck-worktree--git-ok path "commit" "-q" "-m" "submodule")
    (make-directory (expand-file-name "sub" path))
    (agent-shell-deck-test--refuses-removal path shell)))

(ert-deftest agent-shell-deck-worktree-test-remove-rechecks-after-confirming ()
  ;; An agent may write while the confirmation is open.
  (agent-shell-deck-test--with-doomed-worktree (repo path shell)
    (cl-letf (((symbol-function 'yes-or-no-p)
               (lambda (_)
                 (with-temp-file (expand-file-name "late.txt" path) (insert "x"))
                 t)))
      (should-error (agent-shell-deck-worktree-remove path) :type 'user-error))
    (should (buffer-live-p shell))
    (should (file-exists-p (expand-file-name "late.txt" path)))))

(ert-deftest agent-shell-deck-worktree-test-new-ignores-missing-locked-worktree ()
  ;; A locked worktree on unmounted media is listed but has no directory.
  (agent-shell-deck-test--with-repo repo
    (let* ((parked (agent-shell-deck-worktree-create
                    repo "parked" (agent-shell-deck-worktree-sibling-location repo "parked") "main"))
           (away (concat (directory-file-name parked) "-unmounted")))
      (agent-shell-deck-worktree--git-ok repo "worktree" "lock" parked)
      (rename-file (directory-file-name parked) away)
      (cl-letf (((symbol-function 'agent-shell-deck-compat-start) #'ignore)
                ((symbol-function 'agent-shell-deck--ensure-mode) #'ignore))
        (agent-shell-deck-worktree-new
         repo "topic" "main" (agent-shell-deck-worktree-sibling-location repo "topic") 'config))
      (should (agent-shell-deck-test--branch-exists-p repo "topic")))))

(ert-deftest agent-shell-deck-worktree-test-errors-say-why ()
  (agent-shell-deck-test--with-repo repo
    (let ((err (should-error (agent-shell-deck-worktree-create
                              repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic")
                              "mian")
                             :type 'user-error)))
      (should (string-match-p "Not a commit: mian" (cadr err))))
    ;; Git refusing a repository it does not trust is not "no repository".
    (let* ((process-environment (cons "GIT_TEST_ASSUME_DIFFERENT_OWNER=1" process-environment))
           (err (should-error (agent-shell-deck-worktree--main-root repo) :type 'user-error)))
      (should (string-match-p "dubious ownership" (cadr err))))))

(ert-deftest agent-shell-deck-worktree-test-git-ignores-inherited-repository-variables ()
  ;; Emacs started by Git for another repository (as GIT_EDITOR, say)
  ;; inherits variables that would redirect Git there.
  (agent-shell-deck-test--with-repo repo
    (let* ((other (expand-file-name "other-index" (file-name-directory (directory-file-name repo))))
           (process-environment (cons (concat "GIT_INDEX_FILE=" other) process-environment))
           (path (agent-shell-deck-worktree-create
                  repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main")))
      (should-not (file-exists-p other))
      (should (equal (agent-shell-deck-worktree--git-ok path "status" "--porcelain") "")))))

(ert-deftest agent-shell-deck-worktree-test-remove-kills-sessions-after-confirming ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let* ((path (agent-shell-deck-worktree-create
                    repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main"))
             (shell (agent-shell-deck-test--shell "s"))
             (prompt nil))
        (with-current-buffer shell (setq default-directory path))
        ;; Declining keeps both.
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (p) (setq prompt p) nil)))
          (agent-shell-deck-worktree-remove path))
        (should (string-match-p "killing session s" prompt))
        (should (buffer-live-p shell))
        (should (file-exists-p path))
        ;; From the session's own line, confirming removes both.
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t))
                  ((symbol-function 'agent-shell-deck--session-at-point) (lambda () shell)))
          (call-interactively #'agent-shell-deck-worktree-remove))
        (should-not (buffer-live-p shell))
        (should-not (file-exists-p path))))))

(ert-deftest agent-shell-deck-worktree-test-remove-through-symlink ()
  ;; Git lists worktrees with symlinks resolved; a session's directory
  ;; may be reached through one.
  (agent-shell-deck-test--with-repo repo
    (let* ((base (file-name-directory (directory-file-name repo)))
           (link (expand-file-name "link" base))
           (path (progn (make-symbolic-link base link)
                        (agent-shell-deck-worktree-create
                         repo "topic" (expand-file-name "link/topic/" base) "main"))))
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) t)))
        (agent-shell-deck-worktree-remove path))
      (should-not (file-exists-p (expand-file-name "topic" base)))
      (should (agent-shell-deck-test--branch-exists-p repo "topic")))))

(ert-deftest agent-shell-deck-worktree-test-remove-main-refused ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (error "Should not ask"))))
        (should-error (agent-shell-deck-worktree-remove repo) :type 'user-error)))))

(ert-deftest agent-shell-deck-worktree-test-remove-declined ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let ((path (agent-shell-deck-worktree-create
                   repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main")))
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) nil)))
          (agent-shell-deck-worktree-remove path))
        (should (file-exists-p path))))))

(ert-deftest agent-shell-deck-worktree-test-uncommitted-count ()
  (agent-shell-deck-test--with-repo repo
    (should (= (agent-shell-deck-worktree--uncommitted repo) 0))
    (with-temp-file (expand-file-name "new.txt" repo) (insert "x"))
    (should (= (agent-shell-deck-worktree--uncommitted repo) 1))))

(ert-deftest agent-shell-deck-worktree-test-option-like-base-rejected ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-sibling-location repo "x")))
      (dolist (base '("-f" "--force" "--lock"))
        (should-error (agent-shell-deck-worktree-create repo "x" path base) :type 'user-error)
        (should-not (file-exists-p path))))))

(ert-deftest agent-shell-deck-worktree-test-option-like-branch-rejected ()
  (agent-shell-deck-test--with-repo repo
    (should-error (agent-shell-deck-worktree-create
                   repo "-f" (agent-shell-deck-worktree-sibling-location repo "f"))
                  :type 'user-error)))

(ert-deftest agent-shell-deck-worktree-test-branch-shadowed-by-tag ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-worktree--git-ok repo "branch" "foo")
    (agent-shell-deck-worktree--git-ok repo "tag" "foo")
    (should (member "foo" (agent-shell-deck-worktree--branches repo)))
    (let ((path (agent-shell-deck-worktree-create
                 repo "foo" (agent-shell-deck-worktree-sibling-location repo "foo"))))
      (should (equal (agent-shell-deck-worktree--current-branch path) "foo")))))

(ert-deftest agent-shell-deck-worktree-test-failed-create-leaves-nothing ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-sibling-location repo "main")))
      (should-error (agent-shell-deck-worktree-create repo "main" path) :type 'user-error)
      (should-not (file-exists-p (file-name-directory (directory-file-name path)))))))

(ert-deftest agent-shell-deck-worktree-test-start-failure-reports-worktree ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-sibling-location repo "topic")))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-start)
                 (lambda (&rest _) (error "No agent binary")))
                ((symbol-function 'agent-shell-deck--ensure-mode) #'ignore))
        (let ((err (should-error (agent-shell-deck-worktree-new repo "topic" "main" path 'c)
                                 :type 'user-error)))
          (should (string-match-p "topic was created, but the agent did not start: No agent binary"
                                  (cadr err)))))
      (should (file-exists-p path)))))

(ert-deftest agent-shell-deck-worktree-test-no-commits ()
  (let* ((dir (file-name-as-directory (make-temp-file "deck-empty-" t)))
         (process-environment (cons "GIT_CONFIG_GLOBAL=/dev/null" process-environment)))
    (unwind-protect
        (progn
          (agent-shell-deck-worktree--git-ok dir "init" "-q")
          (let ((default-directory dir))
            (should-error (agent-shell-deck-worktree--read-args) :type 'user-error)))
      (delete-directory dir t))))

(ert-deftest agent-shell-deck-worktree-test-separate-git-dir-refused ()
  (let* ((base (file-name-as-directory (make-temp-file "deck-sep-" t)))
         (process-environment (cons "GIT_CONFIG_GLOBAL=/dev/null" process-environment)))
    (unwind-protect
        (progn
          (make-directory (expand-file-name "work" base))
          (agent-shell-deck-worktree--git-ok
           (expand-file-name "work" base) "init" "-q"
           (concat "--separate-git-dir=" (expand-file-name "store.git" base)))
          (should-error (agent-shell-deck-worktree--main-root (expand-file-name "work" base))
                        :type 'user-error))
      (delete-directory base t))))

(ert-deftest agent-shell-deck-worktree-test-prunable-not-offered ()
  (agent-shell-deck-test--with-repo repo
    (let ((path (agent-shell-deck-worktree-create
                 repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main")))
      (delete-directory path t)
      (should (equal (agent-shell-deck-worktree--worktrees repo) (list repo))))))

(ert-deftest agent-shell-deck-worktree-test-warnings-not-parsed-as-branches ()
  (agent-shell-deck-test--with-repo repo
    (with-temp-file (expand-file-name ".git/refs/heads/broken" repo) (insert "garbage\n"))
    (should (equal (agent-shell-deck-worktree--branches repo) '("main")))))

(ert-deftest agent-shell-deck-worktree-test-remote-refused ()
  (should-error (agent-shell-deck-worktree--main-root "/ssh:host:/repo/") :type 'user-error))

(ert-deftest agent-shell-deck-worktree-test-dirty-refusal-keeps-sessions ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let* ((path (agent-shell-deck-worktree-create
                    repo "topic" (agent-shell-deck-worktree-sibling-location repo "topic") "main"))
             (shell (agent-shell-deck-test--shell "s")))
        (with-current-buffer shell (setq default-directory path))
        ;; An agent-shell transcript is an untracked file.
        (make-directory (expand-file-name ".agent-shell/transcripts" path) t)
        (with-temp-file (expand-file-name ".agent-shell/transcripts/t.md" path) (insert "x"))
        (cl-letf (((symbol-function 'yes-or-no-p) (lambda (_) (error "Should not ask"))))
          (should-error (agent-shell-deck-worktree-remove path) :type 'user-error))
        (should (buffer-live-p shell))
        (should (file-exists-p (expand-file-name ".agent-shell/transcripts/t.md" path)))))))

(ert-deftest agent-shell-deck-worktree-test-remove-unknown-path-refused ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let ((other (expand-file-name "sub/" repo)))
        (make-directory other)
        (should-error (agent-shell-deck-worktree-remove other) :type 'user-error)
        (should (file-exists-p other))))))

(ert-deftest agent-shell-deck-worktree-test-remote-head-not-a-branch ()
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-worktree--git-ok repo "update-ref" "refs/remotes/origin/feature" "HEAD")
    (agent-shell-deck-worktree--git-ok repo "symbolic-ref" "refs/remotes/origin/HEAD"
                                       "refs/remotes/origin/feature")
    (should (equal (agent-shell-deck-worktree--branches repo t) '("feature")))))

(defun agent-shell-deck-test--status-directory (buffer)
  "Return the directory `agent-shell-deck-worktree-status' opens for BUFFER."
  (let (opened)
    (cl-letf (((symbol-function 'magit-status-setup-buffer) (lambda (d) (setq opened d)))
              ((symbol-function 'vc-dir) (lambda (d &rest _) (setq opened d))))
      (agent-shell-deck-worktree-status buffer))
    opened))

(ert-deftest agent-shell-deck-worktree-test-status-opens-checkout ()
  ;; The session's Git checkout, not the project grouping it: a backend
  ;; may claim a directory containing repositories, and a submodule is
  ;; grouped under its parent.
  (agent-shell-deck-test--with-dir dir
    (agent-shell-deck-test--with-fake
      (let* ((outer (expand-file-name "item/" dir))
             (repo (agent-shell-deck-test--repo outer "repo"))
             (sub (expand-file-name "sub/" repo))
             (tree (agent-shell-deck-test--linked-worktree
                    repo (expand-file-name "repo-worktrees/topic/" outer)))
             (project-find-functions
              (cons (lambda (d) (when (file-in-directory-p d outer) (cons 'transient outer)))
                    project-find-functions))
             (shell (agent-shell-deck-test--shell "s")))
        (agent-shell-deck-test--write (expand-file-name ".git/modules/sub/HEAD" repo)
                                      "ref: refs/heads/pinned\n")
        (agent-shell-deck-test--write (expand-file-name ".git" sub)
                                      "gitdir: ../.git/modules/sub\n")
        (dolist (case `((,(expand-file-name "src/" repo) . ,repo)
                        (,sub . ,sub)
                        (,tree . ,tree)
                        (,outer . ,outer)))
          (make-directory (car case) t)
          (with-current-buffer shell (setq default-directory (car case)))
          (agent-shell-deck-clear-cache)
          (should (file-equal-p (agent-shell-deck-test--status-directory shell)
                                (cdr case))))))))

(ert-deftest agent-shell-deck-worktree-test-new-from-session-in-nested-repo ()
  ;; A session at point in a repository that a project backend groups
  ;; under an enclosing directory names that repository.
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let* ((outer (file-name-directory (directory-file-name repo)))
             (project-find-functions
              (cons (lambda (d) (when (file-in-directory-p d outer) (cons 'transient outer)))
                    project-find-functions))
             (shell (agent-shell-deck-test--shell "s")))
        (with-current-buffer shell (setq default-directory repo))
        (cl-letf (((symbol-function 'agent-shell-deck--session-at-point) (lambda () shell))
                  ((symbol-function 'completing-read)
                   (lambda (prompt &rest _) (if (string-prefix-p "Branch" prompt) "topic" "main")))
                  ((symbol-function 'read-directory-name)
                   (lambda (_prompt _dir default &rest _) default))
                  ((symbol-function 'agent-shell-deck-compat-select-config)
                   (lambda (_) 'config)))
          (should (file-equal-p (car (agent-shell-deck-worktree--read-args)) repo)))))))

(ert-deftest agent-shell-deck-worktree-test-new-from-detached-worktree ()
  ;; The default base is the commit checked out where the session is,
  ;; not the HEAD of the main worktree.
  (agent-shell-deck-test--with-repo repo
    (agent-shell-deck-test--with-fake
      (let ((detached (agent-shell-deck-worktree-sibling-location repo "detached"))
            (shell (agent-shell-deck-test--shell "s")))
        (agent-shell-deck-worktree--git-ok repo "worktree" "add" "-q" "--detach" detached "HEAD")
        (agent-shell-deck-worktree--git-ok repo "commit" "-q" "--allow-empty" "-m" "later")
        (with-current-buffer shell (setq default-directory detached))
        (cl-letf (((symbol-function 'agent-shell-deck--session-at-point) (lambda () shell))
                  ((symbol-function 'completing-read)
                   (lambda (prompt _collection &optional _pred _req _init _hist default &rest _)
                     (if (string-prefix-p "Branch" prompt) "topic" default)))
                  ((symbol-function 'read-directory-name)
                   (lambda (_prompt _dir default &rest _) default))
                  ((symbol-function 'agent-shell-deck-compat-select-config)
                   (lambda (_) 'config)))
          (pcase-let ((`(,_root ,_branch ,base . ,_) (agent-shell-deck-worktree--read-args)))
            (should (equal (agent-shell-deck-worktree--git-ok
                            repo "rev-parse" (concat base "^{commit}"))
                           (agent-shell-deck-worktree--git-ok detached "rev-parse" "HEAD")))))))))

(ert-deftest agent-shell-deck-worktree-test-new-reports-changes-left-on-base ()
  ;; Uncommitted changes are reported for the checkouts on the commit the
  ;; new worktree starts from, wherever the command was run.
  (agent-shell-deck-test--with-repo repo
    (let ((side (agent-shell-deck-worktree-create
                 repo "side" (agent-shell-deck-worktree-sibling-location repo "side") "main"))
          (said nil))
      (agent-shell-deck-worktree--git-ok side "commit" "-q" "--allow-empty" "-m" "side")
      (with-temp-file (expand-file-name "file.txt" repo) (insert "main\n"))
      (with-temp-file (expand-file-name "file.txt" side) (insert "side\n"))
      (with-temp-file (expand-file-name "new.txt" side) (insert "x"))
      (cl-letf (((symbol-function 'agent-shell-deck-compat-start) #'ignore)
                ((symbol-function 'agent-shell-deck--ensure-mode) #'ignore)
                ((symbol-function 'message)
                 (lambda (format &rest args) (setq said (apply #'format-message format args)))))
        (agent-shell-deck-worktree-new
         repo "topic" "side" (agent-shell-deck-worktree-sibling-location repo "topic") 'config)
        (should (string-match-p (regexp-quote (format "2 uncommitted changes in %s not included"
                                                      (abbreviate-file-name side)))
                                said))
        (should-not (string-match-p (regexp-quote (abbreviate-file-name repo)) said))
        ;; An existing branch checked out nowhere else leaves nothing behind.
        (agent-shell-deck-worktree--git-ok repo "branch" "spare" "main~0")
        (agent-shell-deck-worktree--git-ok repo "commit" "-q" "-a" "-m" "main")
        (agent-shell-deck-worktree-new
         repo "spare" nil (agent-shell-deck-worktree-sibling-location repo "spare") 'config)
        (should-not (string-match-p "uncommitted" said))))))

(provide 'agent-shell-deck-worktree-test)
;;; agent-shell-deck-worktree-test.el ends here
