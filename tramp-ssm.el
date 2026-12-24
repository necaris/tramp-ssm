;;; tramp-ssm.el --- TRAMP method for AWS Systems Manager Session Manager  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Rami Chowdhury

;; Author: Rami Chowdhury <rami.chowdhury@gmail.com>
;; URL: https://github.com/necaris/tramp-ssm
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))
;; Keywords: comm, tools, unix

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

;; Adds an `ssm' TRAMP method backed by `aws ssm start-session',
;; allowing remote paths such as `/ssm:profile@host:/path' or
;; `/ssm:host:/path'.
;;
;; Hostnames may be EC2/managed instance IDs (`i-...' / `mi-...') or
;; `ComputerName' values (full or short hostname), resolved and cached
;; per AWS profile via `aws ssm describe-instance-information'.
;; Both AWS profiles (from `~/.aws/config' / `AWS_CONFIG_FILE') and
;; online Linux instance hostnames support TRAMP completion.
;;
;; Usage:
;;
;;   (with-eval-after-load 'tramp
;;     (tramp-ssm-setup))
;;
;; Requires the AWS CLI and its Session Manager plugin.

;;; Code:

(require 'tramp)

(defgroup tramp-ssm nil
  "TRAMP method for AWS Systems Manager Session Manager."
  :group 'tramp
  :prefix "tramp-ssm-")

(defcustom tramp-ssm-aws-program "aws"
  "AWS CLI executable used by `tramp-ssm'."
  :type 'string)

(defcustom tramp-ssm-method "ssm"
  "TRAMP method name registered for AWS SSM sessions.
Changes take effect on the next call to `tramp-ssm-setup'."
  :type 'string)

(defcustom tramp-ssm-aws-config-file nil
  "Path to the AWS config file used for profile completion.
When nil, fall back to `AWS_CONFIG_FILE' or `~/.aws/config'."
  :type '(choice (const :tag "Default (~/.aws/config)" nil)
                 file))

(defvar tramp-ssm--cache (make-hash-table :test #'equal)
  "Map of AWS profile (nil for ambient) to (ID . COMPUTER-NAME) pairs.")

(defvar tramp-ssm--completion-profile nil
  "AWS profile typed before `@' in the `ssm' file name being completed.")

(defun tramp-ssm--call-aws (&rest args)
  "Run `tramp-ssm-aws-program' with ARGS and return stdout as a string.
Signal an error carrying stderr on non-zero exit."
  (let ((stderr (make-temp-file "tramp-ssm-")))
    (unwind-protect
        (with-temp-buffer
          ;; `default-directory' may be remote; run the CLI locally.
          (let* ((default-directory temporary-file-directory)
                 (status (apply #'call-process tramp-ssm-aws-program nil
                                (list t stderr) nil args)))
            (unless (zerop status)
              (erase-buffer)
              (insert-file-contents stderr)
              (error "Listing SSM instances failed (exit %d): %s"
                     status (string-trim (buffer-string))))
            (buffer-string)))
      (delete-file stderr))))

(defun tramp-ssm--parse-instances (output)
  "Parse tab-separated `aws' OUTPUT into (ID . COMPUTER-NAME) pairs."
  (seq-keep (lambda (line)
              (pcase (split-string line "\t")
                (`(,id ,name . ,_)
                 (unless (or (string-empty-p id) (string-empty-p name))
                   (cons id name)))))
            (split-string output "\n" t)))

(defun tramp-ssm--instances (&optional profile)
  "Return online Linux SSM instances of PROFILE as (ID . COMPUTER-NAME).
Signal an error carrying the `aws' message when the listing fails."
  (with-memoization (gethash profile tramp-ssm--cache)
    (tramp-ssm--parse-instances
     (apply #'tramp-ssm--call-aws
            `("ssm" "describe-instance-information"
              ,@(and profile (list "--profile" profile))
              "--filters" "Key=PingStatus,Values=Online"
              "Key=PlatformTypes,Values=Linux"
              "--query"
              "InstanceInformationList[].[InstanceId,ComputerName]"
              "--output" "text")))))

(defun tramp-ssm--short-name (name)
  "Return the first DNS label of NAME, or nil."
  (car (split-string (or name "") "\\." t)))

(defun tramp-ssm--match-host (host instances)
  "Return the IDs in INSTANCES whose full or short name is HOST."
  (seq-keep (pcase-lambda (`(,id . ,name))
              (when (or (equal host name)
                        (equal host (tramp-ssm--short-name name)))
                id))
            instances))

(defun tramp-ssm--target (vec)
  "Return the instance ID for the host of VEC.
The user part of VEC, when present, names the AWS profile."
  (let ((host (tramp-file-name-host vec))
        (profile (tramp-file-name-user vec)))
    (if (string-match-p "\\`m?i-[0-9a-f]+\\'" host)
        host
      (pcase (tramp-ssm--match-host
              host
              (condition-case err
                  (tramp-ssm--instances profile)
                (error (tramp-error vec 'file-error "%s"
                                    (error-message-string err)))))
        (`(,id) id)
        ('() (tramp-error vec 'file-error
                          "No online SSM instance named `%s' for profile %s"
                          host (or profile "(ambient)")))
        (ids (tramp-error vec 'file-error
                          "SSM name `%s' is ambiguous: %s"
                          host (string-join ids " ")))))))

(defun tramp-ssm--complete-hosts ()
  "Return TRAMP (USER HOST) completions for SSM instances.
List `tramp-ssm--completion-profile', falling back to the ambient profile."
  (seq-keep (pcase-lambda (`(,_ . ,name))
              (when-let* ((short (tramp-ssm--short-name name)))
                (list nil short)))
            (ignore-errors
              (tramp-ssm--instances tramp-ssm--completion-profile))))

(defun tramp-ssm--complete-profiles (&optional file)
  "Return TRAMP (USER HOST) completions for the AWS profiles in config FILE."
  (let ((path (expand-file-name (or file
                                    tramp-ssm-aws-config-file
                                    (getenv "AWS_CONFIG_FILE")
                                    "~/.aws/config"))))
    (when (file-readable-p path)
      (with-temp-buffer
        (insert-file-contents path)
        (let (profiles)
          (while (re-search-forward "^\\[\\(?:profile +\\)?\\([^]\n]+\\)\\]" nil t)
            (let ((name (string-trim (match-string 1))))
              (unless (string-match-p "\\`\\(?:sso-session\\|services\\) " name)
                (push (list name nil) profiles))))
          (nreverse profiles))))))

(defun tramp-ssm--complete (_method)
  "Return TRAMP (USER HOST) completions for `tramp-ssm-method'."
  (append (unless tramp-ssm--completion-profile
            (tramp-ssm--complete-profiles))
          (tramp-ssm--complete-hosts)))

(defun tramp-ssm--bind-completion-profile (fn filename directory)
  "Call FN on FILENAME and DIRECTORY with the typed AWS profile bound.
Bind `tramp-ssm--completion-profile' to the profile before `@' so
`tramp-ssm--complete-hosts' lists that profile's instances."
  (let* ((name (concat directory filename))
         (re (format "[/|]%s:\\([^/|:@]+\\)@[^/|:@]*\\'"
                     (regexp-quote tramp-ssm-method)))
         (tramp-ssm--completion-profile
          (and (string-match re name)
               (match-string 1 name))))
    (funcall fn filename directory)))

(defun tramp-ssm--expand-host-args (args)
  "Resolve `%h' to an instance ID in `ssm' login ARGS.
ARGS are those of `tramp-expand-args': VEC, PARAMETER, DEFAULT, and
a spec list in which the first entry for a key wins."
  (pcase-let ((`(,vec ,parameter ,default . ,spec) args))
    (if (and (eq parameter 'tramp-login-args)
             (equal (tramp-file-name-method vec) tramp-ssm-method))
        `(,vec ,parameter ,default ?h ,(tramp-ssm--target vec) ,@spec)
      args)))

;;;###autoload
(defun tramp-ssm-clear-cache ()
  "Clear cached SSM instance listings."
  (interactive)
  (clrhash tramp-ssm--cache)
  (message "Cleared tramp-ssm instance cache"))

;;;###autoload
(defun tramp-ssm-setup ()
  "Register the `ssm' TRAMP method, its completion, and host resolution."
  (setq tramp-methods (assoc-delete-all tramp-ssm-method tramp-methods))
  (push `(,tramp-ssm-method
          (tramp-login-program ,tramp-ssm-aws-program)
          (tramp-login-args (("ssm" "start-session")
                             ("--profile" "%u")
                             ("--target" "%h")))
          (tramp-remote-shell "/bin/sh")
          (tramp-remote-shell-login ("-l"))
          (tramp-remote-shell-args ("-c")))
        tramp-methods)
  (tramp-set-completion-function
   tramp-ssm-method
   `((tramp-ssm--complete ,tramp-ssm-method)))
  ;; NOTE: Not `tramp-extra-expand-args': that connection-local variable
  ;; follows the final hop's method, so `/ssm:h|sudo:h:' would never
  ;; resolve the `ssm' hop.
  (advice-add 'tramp-expand-args :filter-args #'tramp-ssm--expand-host-args)
  ;; TRAMP has no hook for method-specific completion context; we must add it
  (advice-add 'tramp-completion-handle-file-name-all-completions
              :around #'tramp-ssm--bind-completion-profile))

(defun tramp-ssm-unload-function ()
  "Remove the advice installed by `tramp-ssm-setup'."
  (advice-remove 'tramp-expand-args #'tramp-ssm--expand-host-args)
  (advice-remove 'tramp-completion-handle-file-name-all-completions
                 #'tramp-ssm--bind-completion-profile)
  nil)

(provide 'tramp-ssm)
;;; tramp-ssm.el ends here
