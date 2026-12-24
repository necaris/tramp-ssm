;;; tramp-ssm-test.el --- Tests for tramp-ssm  -*- lexical-binding: t; -*-

;;; Commentary:

;; Runs against a stub `aws' script so no AWS access is needed.

;;; Code:

(require 'ert)
(require 'tramp-ssm)

(defmacro tramp-ssm-test--with-stub-aws (output &rest body)
  "Run BODY with `tramp-ssm-aws-program' printing OUTPUT, logging argv."
  (declare (indent 1))
  `(let* ((dir (make-temp-file "tramp-ssm-test-" t))
          (log (expand-file-name "argv" dir))
          (stub (expand-file-name "aws" dir))
          (tramp-ssm-aws-program stub)
          (tramp-ssm--cache (make-hash-table :test #'equal))
          (tramp-methods (copy-sequence tramp-methods))
          (tramp-completion-function-alist
           (copy-sequence tramp-completion-function-alist)))
     (unwind-protect
         (progn
           (tramp-ssm-setup)
           (with-temp-file stub
             (insert "#!/bin/sh\n"
                     (format "echo \"$*\" >> %s\n" (shell-quote-argument log))
                     (format "printf '%%s' %s\n" (shell-quote-argument ,output))))
           (set-file-modes stub #o755)
           ,@body)
       (tramp-ssm-unload-function)
       (delete-directory dir t))))

(defconst tramp-ssm-test--listing
  "i-0abc\tweb1.example.internal\ni-0def\tdb1.example.internal\n\
i-0123\tweb1.other.internal\nmi-0aa\t\n")

(ert-deftest tramp-ssm-test-parse-instances ()
  (should (equal (tramp-ssm--parse-instances tramp-ssm-test--listing)
                 '(("i-0abc" . "web1.example.internal")
                   ("i-0def" . "db1.example.internal")
                   ("i-0123" . "web1.other.internal")))))

(ert-deftest tramp-ssm-test-match-host ()
  (let ((insts (tramp-ssm--parse-instances tramp-ssm-test--listing)))
    (should (equal (tramp-ssm--match-host "db1" insts) '("i-0def")))
    (should (equal (tramp-ssm--match-host "web1.other.internal" insts)
                   '("i-0123")))
    (should (equal (tramp-ssm--match-host "web1" insts) '("i-0abc" "i-0123")))
    (should-not (tramp-ssm--match-host "nope" insts))))

(ert-deftest tramp-ssm-test-target ()
  (tramp-ssm-test--with-stub-aws tramp-ssm-test--listing
    (should (equal (tramp-ssm--target
                    (tramp-dissect-file-name "/ssm:i-0feed:/"))
                   "i-0feed"))
    (should (equal (tramp-ssm--target
                    (tramp-dissect-file-name "/ssm:prod@db1:/"))
                   "i-0def"))
    (should-error (tramp-ssm--target (tramp-dissect-file-name "/ssm:web1:/")))
    (should-error (tramp-ssm--target (tramp-dissect-file-name "/ssm:nope:/")))
    (let ((argv (with-temp-buffer
                  (insert-file-contents log)
                  (buffer-string))))
      (should (string-match-p "--profile prod" argv))
      ;; The prod listing is cached; only the ambient one runs again.
      (should (= 2 (length (split-string argv "\n" t)))))))

(ert-deftest tramp-ssm-test-aws-failure ()
  (let* ((tramp-ssm-aws-program "false")
         (tramp-ssm--cache (make-hash-table :test #'equal)))
    (should-error (tramp-ssm--instances "prod"))
    (should-not (tramp-ssm--complete-hosts))))

(ert-deftest tramp-ssm-test-complete-profiles ()
  (let ((file (make-temp-file "aws-config")))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert "[default]\nregion=x\n[profile prod]\n"
                    "[sso-session corp]\n[services svc]\n[profile  dev ]\n"))
          (should (equal (tramp-ssm--complete-profiles file)
                         '(("default" nil) ("prod" nil) ("dev" nil)))))
      (delete-file file))))

(ert-deftest tramp-ssm-test-login-args ()
  (tramp-ssm-test--with-stub-aws tramp-ssm-test--listing
    (dolist (case '(("/ssm:prod@db1:/" "--profile" "prod" "--target" "i-0def")
                    ("/ssm:i-0abc:/" "--target" "i-0abc")
                    ;; The `ssm' hop resolves even when it is not the last.
                    ("/ssm:prod@db1|sudo:root@db1:/"
                     "--profile" "prod" "--target" "i-0def")))
      (let* ((vec (tramp-dissect-file-name (car case)))
             (hop (car (tramp-compute-multi-hops vec))))
        (should (equal (mapcar #'substring-no-properties
                               (tramp-expand-args
                                hop 'tramp-login-args nil
                                ?h (tramp-file-name-host hop)
                                ?u (or (tramp-file-name-user hop) "")))
                       `("ssm" "start-session" ,@(cdr case))))
        (tramp-cleanup-connection vec t t)))))

(ert-deftest tramp-ssm-test-completion-end-to-end ()
  (tramp-ssm-test--with-stub-aws tramp-ssm-test--listing
    (let ((tramp-ssm-aws-config-file (expand-file-name "config" dir))
          (minibuffer-completing-file-name t))
      (with-temp-file tramp-ssm-aws-config-file
        (insert "[profile prod]\n[profile dev]\n"))
      (let ((root (file-name-all-completions "" "/ssm:"))
            (prod (file-name-all-completions "" "/ssm:prod@")))
        (should (member "prod@" root))
        (should (member "dev@" root))
        (should (member "db1:" root))
        (should (member "db1:" prod))
        (should-not (member "prod@" prod)))
      (let ((argv (with-temp-buffer
                    (insert-file-contents log)
                    (buffer-string))))
        (should (string-match-p "--profile prod" argv))))))

(ert-deftest tramp-ssm-test-completion-profile-binding ()
  (let (seen)
    (tramp-ssm--bind-completion-profile
     (lambda (&rest _) (setq seen tramp-ssm--completion-profile))
     "we" "/ssm:prod@")
    (should (equal seen "prod"))
    (tramp-ssm--bind-completion-profile
     (lambda (&rest _) (setq seen tramp-ssm--completion-profile))
     "we" "/ssm:")
    (should-not seen)))

(provide 'tramp-ssm-test)
;;; tramp-ssm-test.el ends here
