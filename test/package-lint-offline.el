;;; package-lint-offline.el --- Run package-lint without archive access -*- lexical-binding: t; -*-

;;; Commentary:

;; package-lint checks that every Package-Requires dependency is
;; installable, using `package-archive-contents'.  When the archives are
;; unreachable, register the dependency checkouts found on `load-path'
;; as archive entries instead, at the versions their headers declare.

;;; Code:

(require 'package)
(require 'lisp-mnt)

(defun package-lint-offline--register (&rest _)
  "Register dependency checkouts as archive entries if none are known."
  (unless package-archive-contents
    (package-lint-offline--add-entries)))

(defun package-lint-offline--add-entries ()
  "Add the dependency checkouts on `load-path' to the archive contents."
  (dolist (spec '((agent-shell . "agent-shell.el")
                  (acp . "acp.el")
                  (shell-maker . "shell-maker.el")))
    (when-let* ((file (locate-library (cdr spec) t)))
      (with-temp-buffer
        (insert-file-contents file)
        (let ((version (or (lm-header "Version") (lm-header "Package-Version"))))
          (push (list (car spec)
                      (package-desc-create :name (car spec)
                                           :version (version-to-list version)
                                           :archive "offline"))
                package-archive-contents))))))

;; `package-lint-batch-and-exit' re-runs `package-initialize', which
;; reloads the (empty) archive contents, so register after each run.
(advice-add 'package-initialize :after #'package-lint-offline--register)

(provide 'package-lint-offline)
;;; package-lint-offline.el ends here
