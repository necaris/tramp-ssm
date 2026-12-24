EMACS ?= emacs
PACKAGE := tramp-ssm
EL := $(PACKAGE).el
ELPA_DIR ?= $(CURDIR)/.elpa
BATCH := $(EMACS) -Q --batch -L . -L test

.PHONY: all compile lint checkdoc test clean

all: compile lint checkdoc test

compile:
	$(BATCH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile $(EL)

lint:
	$(BATCH) --eval "(progn \
	  (require 'package) \
	  (setq package-user-dir \"$(ELPA_DIR)\") \
	  (add-to-list 'package-archives '(\"melpa\" . \"https://melpa.org/packages/\") t) \
	  (package-initialize) \
	  (unless (package-installed-p 'package-lint) \
	    (package-refresh-contents) (package-install 'package-lint)))" \
	  -f package-lint-batch-and-exit $(EL)

checkdoc:
	$(BATCH) --eval "(progn (require 'checkdoc) \
	  (setq checkdoc-diagnostic-buffer \"*checkdoc*\") \
	  (with-current-buffer (find-file-noselect \"$(EL)\") \
	    (checkdoc-current-buffer t)) \
	  (with-current-buffer (get-buffer-create \"*checkdoc*\") \
	    (goto-char (point-min)) \
	    (when (re-search-forward \"^$(EL):\" nil t) \
	      (message \"%s\" (buffer-string)) (kill-emacs 1))))"

test:
	$(BATCH) -l test/$(PACKAGE)-test.el -f ert-run-tests-batch-and-exit

clean:
	rm -rf *.elc test/*.elc $(ELPA_DIR)
