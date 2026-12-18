;;; agent-shell-deck-worktree.el --- Git worktrees for agent sessions -*- lexical-binding: t; -*-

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

;; Run agents on separate Git worktrees: create a worktree on a new or
;; existing branch and start an agent in it, remove a worktree once its
;; sessions are gone, and open Magit (or VC) on a session's checkout.
;;
;; Worktrees separate source trees; they are not a security boundary.
;; An agent in a worktree can still read and write anywhere its process
;; can.
;;
;; Every Git operation is a plain `git' invocation with an argument list.
;; Nothing here passes --force, deletes branches, or discards changes:
;; when Git refuses, its message is shown and nothing is changed.

;;; Code:

(require 'agent-shell-deck)

(declare-function magit-status-setup-buffer "magit-status")

(defcustom agent-shell-deck-worktree-location-function
  #'agent-shell-deck-worktree-sibling-location
  "Function returning the default directory for a new worktree.
It is called with the main worktree root and the branch name and returns
a directory name.  The directory is offered for confirmation before the
worktree is created."
  :type '(choice (function-item agent-shell-deck-worktree-sibling-location)
                 (function-item agent-shell-deck-worktree-inside-location)
                 function)
  :group 'agent-shell-deck)

(defun agent-shell-deck-worktree--slug (branch)
  "Return BRANCH as a single directory name."
  (replace-regexp-in-string "[^[:alnum:]._-]+" "-" branch))

(defun agent-shell-deck-worktree-sibling-location (root branch)
  "Return ROOT-worktrees/BRANCH, next to the repository at ROOT.
Keeps worktrees out of the main checkout, so tools that search the
repository do not see them."
  (let ((root (directory-file-name (expand-file-name root))))
    (file-name-as-directory
     (expand-file-name (agent-shell-deck-worktree--slug branch)
                       (concat root "-worktrees")))))

(defun agent-shell-deck-worktree-inside-location (root branch)
  "Return ROOT/.agent-shell/worktrees/BRANCH, inside the repository.
This is where agent-shell's own `agent-shell-new-worktree-shell' puts
worktrees; the directory should be ignored by Git."
  (file-name-as-directory
   (expand-file-name (agent-shell-deck-worktree--slug branch)
                     (expand-file-name ".agent-shell/worktrees" root))))

;;;; Git

(defvar agent-shell-deck-worktree--local-env-vars nil
  "Names of Git's repository-local environment variables, once read.")

(defun agent-shell-deck-worktree--local-env-vars ()
  "Return the names of Git's repository-local environment variables.
Inherited, they would point Git at another repository: Emacs started by
Git (as GIT_EDITOR, say) inherits GIT_INDEX_FILE and others."
  (or agent-shell-deck-worktree--local-env-vars
      (with-temp-buffer
        (let ((process-environment (append '("GIT_DIR" "GIT_WORK_TREE") process-environment))
              (default-directory temporary-file-directory))
          (when (eq 0 (condition-case nil
                          (process-file "git" nil t nil "rev-parse" "--local-env-vars")
                        (file-missing nil)))
            (setq agent-shell-deck-worktree--local-env-vars
                  (split-string (buffer-string))))))
      ;; Git is missing or failed; the command run next reports why.
      '("GIT_DIR" "GIT_WORK_TREE" "GIT_INDEX_FILE" "GIT_COMMON_DIR" "GIT_OBJECT_DIRECTORY")))

(defun agent-shell-deck-worktree--git (directory &rest args)
  "Run git with ARGS in DIRECTORY; return (EXIT-CODE OUTPUT ERRORS).
OUTPUT is standard output and ERRORS standard error, both trimmed, kept
apart so warnings never end up in parsed output.  Repository-local
variables in the environment are unset."
  (let ((default-directory (file-name-as-directory directory))
        (process-environment (append (agent-shell-deck-worktree--local-env-vars)
                                     process-environment))
        (coding-system-for-read 'utf-8-unix)
        (errors (make-temp-file "agent-shell-deck-git-")))
    (unwind-protect
        (with-temp-buffer
          (let ((code (condition-case err
                          (apply #'process-file "git" nil (list t errors) nil args)
                        (file-missing
                         (user-error "Cannot run git: %s" (error-message-string err))))))
            (list code
                  (string-trim (buffer-string))
                  (with-temp-buffer
                    (insert-file-contents errors)
                    (string-trim (buffer-string))))))
      (delete-file errors))))

(defun agent-shell-deck-worktree--git-ok (directory &rest args)
  "Run git with ARGS in DIRECTORY; return its output or signal a user error."
  (pcase-let ((`(,code ,output ,errors) (apply #'agent-shell-deck-worktree--git directory args)))
    (unless (eq code 0)
      (user-error "Git %s failed: %s" (string-join args " ")
                  (if (string-empty-p errors) output errors)))
    output))

(defun agent-shell-deck-worktree--main-root (directory)
  "Return the main worktree root of the repository containing DIRECTORY.
Signal a user error for remote directories, outside a Git repository,
and for layouts without a .git directory in the main checkout (bare
repositories, submodules, separate Git directories)."
  (when (file-remote-p directory)
    (user-error "Worktrees on remote directories are not supported: %s" directory))
  (unless (file-directory-p directory)
    (user-error "Not a directory: %s" directory))
  (pcase-let ((`(,code ,common ,errors)
               (agent-shell-deck-worktree--git
                directory "rev-parse" "--path-format=absolute" "--git-common-dir")))
    (unless (eq code 0)
      ;; Git also refuses repositories it does not trust; say so.
      (user-error "Not a usable Git repository: %s: %s"
                  (abbreviate-file-name directory)
                  (car (split-string errors "\n"))))
    (let ((common (directory-file-name common)))
      (unless (equal (file-name-nondirectory common) ".git")
        (user-error "Unsupported repository layout (Git directory %s is not a .git \
directory of a checkout)" common))
      (file-name-directory common))))

(defun agent-shell-deck-worktree--branches (root &optional remote)
  "Return the local branch names of the repository at ROOT.
With REMOTE non-nil, return remote-tracking branch names without their
remote, instead."
  (remove "HEAD"                         ; origin/HEAD is a pointer, not a branch
          (split-string (agent-shell-deck-worktree--git-ok
                         root "for-each-ref"
                         (if remote "--format=%(refname:lstrip=3)" "--format=%(refname:lstrip=2)")
                         (if remote "refs/remotes" "refs/heads"))
                        "\n" t)))

(defun agent-shell-deck-worktree--worktree-entries (root)
  "Return the worktrees of the repository at ROOT as (DIRECTORY . LINES).
LINES are the other lines Git lists for the worktree, such as
\"HEAD <commit>\" or \"locked\".  The main worktree comes first.
Worktrees whose directory is gone, which Git calls prunable, are left
out."
  (delq nil
        (mapcar (lambda (entry)
                  (unless (string-match-p "^prunable" entry)
                    (let ((lines (split-string entry "\n")))
                      (cons (file-name-as-directory
                             (string-remove-prefix "worktree " (car lines)))
                            (cdr lines)))))
                (split-string (agent-shell-deck-worktree--git-ok
                               root "worktree" "list" "--porcelain")
                              "\n\n" t))))

(defun agent-shell-deck-worktree--worktree-heads (root)
  "Return (WORKTREE . COMMIT) for the worktrees of the repository at ROOT.
The main worktree comes first; prunable worktrees are left out."
  (mapcar (pcase-lambda (`(,tree . ,lines))
            (cons tree (seq-some (lambda (line) (and (string-prefix-p "HEAD " line)
                                                     (substring line 5)))
                                 lines)))
          (agent-shell-deck-worktree--worktree-entries root)))

(defun agent-shell-deck-worktree--worktrees (root)
  "Return the existing worktree roots of the repository at ROOT, main first."
  (mapcar #'car (agent-shell-deck-worktree--worktree-heads root)))

(defun agent-shell-deck-worktree--current-branch (directory)
  "Return the branch checked out in DIRECTORY, or nil if detached."
  (let ((branch (agent-shell-deck-worktree--git-ok directory "branch" "--show-current")))
    (unless (string-empty-p branch) branch)))

(defun agent-shell-deck-worktree-add-args (path branch &optional base)
  "Return the git arguments adding a worktree at PATH for BRANCH.
With BASE non-nil, create BRANCH from BASE; otherwise check out BRANCH,
which must exist locally or, for Git to create it, as a remote-tracking
branch.  Path and base follow --end-of-options, so neither can be read
as an option."
  (if base
      (list "worktree" "add" "-b" branch "--end-of-options" (expand-file-name path) base)
    (list "worktree" "add" "--end-of-options" (expand-file-name path) branch)))

(defun agent-shell-deck-worktree--uncommitted (root)
  "Return the number of uncommitted changes in the worktree at ROOT.
Every untracked file counts, and submodule changes, whatever the
repository's status settings."
  (length (split-string (agent-shell-deck-worktree--git-ok
                         root "status" "--porcelain" "--untracked-files=all"
                         "--ignore-submodules=none")
                        "\n" t)))

(defun agent-shell-deck-worktree--removal-blockers (root path)
  "Return why the worktree at PATH of the repository at ROOT must stay.
Return a list of reasons, or nil if Git can remove it without losing
anything but ignored build output.  Checked before sessions are
killed, since Git refusing afterwards would leave them killed for
nothing."
  (let ((dirty (agent-shell-deck-worktree--uncommitted path))
        (lines (cdr (seq-find (lambda (entry) (file-equal-p (car entry) path))
                              (agent-shell-deck-worktree--worktree-entries root)))))
    (delq nil
          (list
           (when (> dirty 0)
             (format "%d modified or untracked file%s" dirty (if (= dirty 1) "" "s")))
           ;; agent-shell ignores .agent-shell/ through .git/info/exclude,
           ;; which linked worktrees share; Git would delete transcripts.
           (unless (string-empty-p
                    (agent-shell-deck-worktree--git-ok
                     path "status" "--porcelain" "--ignored=matching"
                     "--untracked-files=all" "--" ".agent-shell"))
             "agent-shell files in .agent-shell/, which Git ignores and would delete")
           (when (seq-some (lambda (line) (string-match-p "\\`locked\\b" line)) lines)
             "it is locked")
           (when (string-match-p "^160000 "
                                 (agent-shell-deck-worktree--git-ok path "ls-files" "--stage"))
             "it contains submodules, which Git does not remove")))))

(defun agent-shell-deck-worktree--left-behind (root revision)
  "Describe the uncommitted changes a worktree from REVISION would lack.
Return a list of strings, one per worktree of the repository at ROOT
whose HEAD is REVISION's commit and that has uncommitted changes.  An
unresolvable REVISION, such as a branch that exists only on a remote,
gives nil."
  (pcase-let ((`(,code ,commit ,_)
               (agent-shell-deck-worktree--git
                root "rev-parse" "--verify" "--quiet" "--end-of-options"
                (concat revision "^{commit}"))))
    (when (eq code 0)
      (seq-keep (pcase-lambda (`(,tree . ,head))
                  ;; A locked worktree may be missing (on unmounted media).
                  (when (and (equal head commit) (file-directory-p tree))
                    (let ((count (agent-shell-deck-worktree--uncommitted tree)))
                      (when (> count 0)
                        (format "%d uncommitted change%s in %s" count
                                (if (= count 1) "" "s") (abbreviate-file-name tree))))))
                (agent-shell-deck-worktree--worktree-heads root)))))

;;;; Commands

(defun agent-shell-deck-worktree--check-removable (root path qualifier)
  "Signal a user error if the worktree at PATH of ROOT cannot be removed.
QUALIFIER follows \"cannot be removed\" in the message."
  (when-let* ((reasons (agent-shell-deck-worktree--removal-blockers root path)))
    (user-error "Worktree %s cannot be removed%s: %s; nothing was changed"
                (abbreviate-file-name path) qualifier (string-join reasons ", "))))

(defun agent-shell-deck-worktree-create (root branch path &optional base)
  "Create a worktree of the repository at ROOT at PATH for BRANCH.
With BASE non-nil, create BRANCH from BASE.  Return PATH as a directory
name.  Signal a user error, changing nothing, if PATH exists or BRANCH or
BASE is invalid.  If Git then fails to add the worktree, its error is
shown; a new BRANCH may be left behind, as `git worktree add -b' leaves
it."
  (let ((path (file-name-as-directory (expand-file-name path))))
    (when (file-exists-p path)
      (user-error "Worktree directory already exists: %s" path))
    (agent-shell-deck-worktree--git-ok root "check-ref-format" "--branch" branch)
    (when (and base
               (not (eq 0 (car (agent-shell-deck-worktree--git
                                root "rev-parse" "--verify" "--quiet" "--end-of-options"
                                (concat base "^{commit}"))))))
      (user-error "Not a commit: %s" base))
    (apply #'agent-shell-deck-worktree--git-ok
           root (agent-shell-deck-worktree-add-args path branch base))
    (agent-shell-deck-clear-cache)
    path))

(defun agent-shell-deck-worktree--read-args ()
  "Read the arguments of `agent-shell-deck-worktree-new'."
  (let* ((directory
          ;; The session's own directory: its project may enclose the
          ;; repository, or contain several.
          (if-let* ((buffer (agent-shell-deck--session-at-point)))
              (agent-shell-deck-session-directory (agent-shell-deck-session buffer))
            (agent-shell-deck--default-directory)))
         (root (agent-shell-deck-worktree--main-root directory))
         (_ (unless (eq 0 (car (agent-shell-deck-worktree--git
                                root "rev-parse" "--verify" "--quiet" "HEAD")))
              (user-error "Repository %s has no commits yet" (abbreviate-file-name root))))
         (branches (agent-shell-deck-worktree--branches root))
         (remote (agent-shell-deck-worktree--branches root t))
         (branch (string-trim (completing-read "Branch (new or existing): "
                                               (seq-uniq (append branches remote)))))
         (_ (when (string-empty-p branch) (user-error "Branch name must not be empty")))
         (base (unless (or (member branch branches) (member branch remote))
                 ;; A detached HEAD is named by its commit: "HEAD" would
                 ;; be resolved in the main worktree.
                 (completing-read (format "Create %s from: " branch) branches nil nil nil nil
                                  (or (agent-shell-deck-worktree--current-branch directory)
                                      (agent-shell-deck-worktree--git-ok
                                       directory "rev-parse" "HEAD")))))
         (proposed (funcall agent-shell-deck-worktree-location-function root branch))
         (path (read-directory-name (format "Worktree directory (default %s): "
                                            (abbreviate-file-name proposed))
                                    (file-name-directory (directory-file-name proposed))
                                    proposed)))
    (list root branch base path
          (agent-shell-deck-compat-select-config "Agent: "))))

;;;###autoload
(defun agent-shell-deck-worktree-new (root branch base path config)
  "Create a Git worktree and start an agent with CONFIG in it.
ROOT is the main worktree of the repository.  BRANCH is checked out at
PATH; with BASE non-nil, BRANCH is created from BASE, otherwise it must
be an existing branch not checked out elsewhere (or a remote-tracking
branch, from which Git creates it).

Interactively, the repository is that of the session at point or the
current buffer.  A new branch is created from a base read with
completion, defaulting to the branch (or detached commit) checked out
there.  Uncommitted changes are not carried over; those in worktrees
already on the commit the new one starts from are reported."
  (interactive (agent-shell-deck-worktree--read-args))
  ;; Counted before creating: a new worktree inside a checkout would
  ;; count as untracked there.
  (let* ((left (agent-shell-deck-worktree--left-behind
                root (or base (concat "refs/heads/" branch))))
         (path (agent-shell-deck-worktree-create root branch path base)))
    (message "Created worktree %s on %s%s"
             (abbreviate-file-name path) branch
             (if left (concat "; " (string-join left ", ") " not included") ""))
    (condition-case err
        (agent-shell-deck--start path config nil)
      (error
       (user-error "Worktree %s on branch %s was created, but the agent did not start: %s"
                   (abbreviate-file-name path) branch (error-message-string err))))))

(defun agent-shell-deck-worktree--sessions-in (path)
  "Return the live sessions whose directory is inside PATH."
  (seq-filter (lambda (session)
                (file-in-directory-p (agent-shell-deck-session-directory session) path))
              (agent-shell-deck-sessions)))

(defun agent-shell-deck-worktree--read-path ()
  "Read a linked worktree to remove, defaulting to the session at point's."
  (or (when-let* ((buffer (agent-shell-deck--session-at-point)))
        (agent-shell-deck-location-worktree
         (agent-shell-deck-session-location (agent-shell-deck-session buffer))))
      (let* ((root (agent-shell-deck-worktree--main-root (agent-shell-deck--default-directory)))
             (linked (cdr (agent-shell-deck-worktree--worktrees root))))
        (unless linked
          (user-error "No linked worktrees in %s" (abbreviate-file-name root)))
        (expand-file-name
         (completing-read "Remove worktree: " (mapcar #'abbreviate-file-name linked) nil t)))))

;;;###autoload
(defun agent-shell-deck-worktree-remove (path)
  "Remove the linked worktree at PATH after confirmation.
The main worktree is never removed.  A worktree is refused before
anything happens if it has modified or untracked files, agent-shell
files in .agent-shell/ (transcripts, even where Git ignores them), a
lock or submodules; commit, move or delete the files first.  Otherwise,
the sessions running in the worktree are named in the confirmation, the
checks are repeated, the sessions are killed and `git worktree remove'
runs without --force.  Other files ignored by Git, such as build
output, are deleted with the worktree.  The branch is kept.

Interactively, PATH is the worktree of the session at point, or read."
  (interactive (list (agent-shell-deck-worktree--read-path)))
  (let* ((path (file-name-as-directory (expand-file-name path)))
         (root (agent-shell-deck-worktree--main-root path))
         (sessions (agent-shell-deck-worktree--sessions-in path)))
    (when (file-equal-p path root)
      (user-error "Refusing to remove the main worktree %s" (abbreviate-file-name root)))
    ;; Git lists worktrees with symlinks resolved.
    (unless (seq-some (lambda (tree) (file-equal-p tree path))
                      (agent-shell-deck-worktree--worktrees root))
      (user-error "Not a worktree of %s: %s" (abbreviate-file-name root)
                  (abbreviate-file-name path)))
    (agent-shell-deck-worktree--check-removable root path "")
    (when (yes-or-no-p
           (format "Remove worktree %s (branch kept, ignored files deleted)%s? "
                   (abbreviate-file-name path)
                   (if sessions
                       (format ", killing session%s %s" (if (cdr sessions) "s" "")
                               (mapconcat #'agent-shell-deck-session-name sessions ", "))
                     "")))
      ;; Agents may have written while the question was open.
      (agent-shell-deck-worktree--check-removable root path " any more")
      (dolist (session sessions)
        (unless (kill-buffer (agent-shell-deck-session-buffer session))
          (user-error "Session %s was not killed; worktree kept"
                      (agent-shell-deck-session-name session))))
      (pcase-let ((`(,code ,output ,errors)
                   (agent-shell-deck-worktree--git root "worktree" "remove"
                                                   "--end-of-options" path)))
        (unless (eq code 0)
          (user-error "Worktree not removed, its files are unchanged: %s"
                      (if (string-empty-p errors) output errors))))
      (agent-shell-deck-clear-cache)
      (agent-shell-deck--schedule-update)
      (message "Removed worktree %s" (abbreviate-file-name path)))))

;;;###autoload
(defun agent-shell-deck-worktree-status (buffer)
  "Show the version-control status of session BUFFER's checkout.
The checkout is the Git working tree containing the session's
directory, which may be a submodule or lie inside a larger project.
Uses Magit when it is installed, otherwise `vc-dir'."
  (interactive (list (agent-shell-deck--session-dwim "Status of session: ")))
  (let* ((session-directory (agent-shell-deck-session-directory
                             (agent-shell-deck-session buffer)))
         (directory (or (locate-dominating-file session-directory ".git")
                        session-directory)))
    (if (require 'magit nil t)
        (magit-status-setup-buffer directory)
      (vc-dir directory))))

(provide 'agent-shell-deck-worktree)
;;; agent-shell-deck-worktree.el ends here
