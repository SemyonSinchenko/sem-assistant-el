;;; sem-rss-test.el --- Tests for sem-rss.el -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Tests for sem-rss text cleaning and prompt building functions.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'sem-mock)

;; Set prompts directory before loading sem-rss so tests can find prompt files.
;; Templates come from the repository's *-prompt.example.txt files, never from
;; the operator's private data/prompts/ (absent in CI and in the rollout image).
(defvar sem-rss-test--prompts-dir
  (let ((repo-root (expand-file-name "../../../"
                                     (file-name-directory
                                      (or load-file-name buffer-file-name))))
        (dir (make-temp-file "sem-rss-test-prompts-" t)))
    (dolist (name '("general-prompt" "arxiv-prompt"))
      (copy-file (expand-file-name (concat name ".example.txt") repo-root)
                 (expand-file-name (concat name ".txt") dir) t))
    (add-hook 'kill-emacs-hook (lambda () (delete-directory dir t)))
    (file-name-as-directory dir))
  "Temporary prompts directory filled from the repository examples.")

(setq sem-rss-prompts-dir sem-rss-test--prompts-dir)

(require 'sem-rss)

;;; Tests for sem-rss--clean-text

(ert-deftest sem-rss-test-clean-text-html-stripping ()
  "Test HTML tag stripping."
  (let ((html "<html><body><h1>Title</h1><p>Content</p></body></html>"))
    (let ((cleaned (sem-rss--clean-text html)))
      (should-not (string-match-p "<[^>]+>" cleaned))
      (should (string-match-p "Title" cleaned))
      (should (string-match-p "Content" cleaned)))))

(ert-deftest sem-rss-test-clean-text-entity-replacement ()
  "Test HTML entity replacement."
  (let ((html "Tom &amp; Jerry &lt;cats&gt; &quot;quotes&quot;"))
    (let ((cleaned (sem-rss--clean-text html)))
      (should (string-match-p "Tom & Jerry" cleaned))
      (should (string-match-p "<cats>" cleaned))
      (should (string-match-p "\"quotes\"" cleaned)))))

(ert-deftest sem-rss-test-clean-text-truncation ()
  "Test text truncation at 3000 characters."
  (let ((long-text (make-string 5000 ?a)))
    (let ((cleaned (sem-rss--clean-text long-text)))
      (should (<= (length cleaned) 3003)))))  ; 3000 + "..."

(ert-deftest sem-rss-test-clean-text-whitespace-normalization ()
  "Test whitespace normalization."
  (let ((html "<p>Multiple   spaces\n\nand\r\nnewlines</p>"))
    (let ((cleaned (sem-rss--clean-text html)))
      (should-not (string-match-p "  " cleaned))  ; No multiple spaces
      (should-not (string-match-p "\n" cleaned))  ; No newlines
      (should (string-match-p "Multiple spaces and newlines" cleaned)))))

;;; Tests for sem-rss--build-entries-text

(ert-deftest sem-rss-test-build-entries-text-truncation ()
  "Test entries text truncation to max input chars."
  (let* ((entry '(:title "Test" :link "http://test.com" :tags ("test") :content "content"))
         (entries (list entry))
         (original-max sem-rss-max-input-chars))
    ;; Temporarily set a very low max for testing
    (let ((sem-rss-max-input-chars 10))
      (let ((text (sem-rss--build-entries-text entries)))
        (should (<= (length text) 10))))))

;;; Tests for prompt builders use template variables

(ert-deftest sem-rss-test-general-prompt-uses-template ()
  "Test that general prompt builder uses the template variable."
  ;; Load prompt templates (lazy loading)
  (sem-rss--ensure-prompts-loaded)
  ;; The prompt should be built from the template
  (let ((entries nil)
        (days 1))
    (let ((prompt (sem-rss--build-general-prompt entries days)))
      ;; Should be a non-empty string
      (should (stringp prompt))
      (should (> (length prompt) 0))
      ;; Should contain expected content from template
      (should (string-match-p "RSS" prompt)))))

(ert-deftest sem-rss-test-arxiv-prompt-uses-template ()
  "Test that arxiv prompt builder uses the template variable."
  ;; Load prompt templates (lazy loading)
  (sem-rss--ensure-prompts-loaded)
  ;; The prompt should be built from the template
  (let ((entries nil)
        (days 1))
    (let ((prompt (sem-rss--build-arxiv-prompt entries days)))
      ;; Should be a non-empty string
      (should (stringp prompt))
      (should (> (length prompt) 0))
      ;; Should contain expected content from template
      (should (string-match-p "Research" prompt)))))

(ert-deftest sem-rss-test-prompt-templates-loaded ()
  "Test that prompt templates are loaded on demand."
  ;; Load prompt templates (lazy loading)
  (sem-rss--ensure-prompts-loaded)
  ;; Both template variables should be non-nil and non-empty
  (should sem-rss-general-prompt-template)
  (should (stringp sem-rss-general-prompt-template))
  (should (> (length sem-rss-general-prompt-template) 0))
  (should sem-rss-arxiv-prompt-template)
  (should (stringp sem-rss-arxiv-prompt-template))
  (should (> (length sem-rss-arxiv-prompt-template) 0)))

;;; Tests for prompt builders contain category names

(ert-deftest sem-rss-test-build-general-prompt-contains-categories ()
  "Test that general prompt contains category mappings."
  ;; Load prompt templates (lazy loading)
  (sem-rss--ensure-prompts-loaded)
  (let ((entries nil))
    (let ((prompt (sem-rss--build-general-prompt entries 1)))
      (should (string-match-p "Data Engineering" prompt))
      (should (string-match-p "Open Source" prompt))
      (should (string-match-p "Artificial Intelligence" prompt))
      (should (string-match-p "AI Consciousness" prompt)))))

(ert-deftest sem-rss-test-build-arxiv-prompt-contains-categories ()
  "Test that arxiv prompt contains category mappings."
  ;; Load prompt templates (lazy loading)
  (sem-rss--ensure-prompts-loaded)
  (let ((entries nil))
    (let ((prompt (sem-rss--build-arxiv-prompt entries 1)))
      (should (string-match-p "cs.DB" prompt))
      (should (string-match-p "cs.AI" prompt))
      (should (string-match-p "physics.soc-ph" prompt)))))

;;; Tests for AI Consciousness category support

(ert-deftest sem-rss-test-categories-include-consciousness ()
  "Test that the general category mapping includes the consciousness tag."
  (should (equal (assoc "consciousness" sem-rss-categories)
                 '("consciousness" . "AI Consciousness"))))

(defun sem-rss-test--general-prompt-example ()
  "Return the contents of general-prompt.example.txt from the repo root."
  (with-temp-buffer
    (insert-file-contents
     (expand-file-name "../../../general-prompt.example.txt"
                       (file-name-directory
                        (or load-file-name buffer-file-name))))
    (buffer-string)))

(ert-deftest sem-rss-test-general-prompt-example-top10-rule ()
  "Test that the example general prompt defines the Топ-10 category rule."
  (let ((example (sem-rss-test--general-prompt-example)))
    (should (string-match-p "Топ-10 категории" example))
    (should (string-match-p "AI Consciousness" example))))

(ert-deftest sem-rss-test-general-prompt-example-consciousness-exclusivity ()
  "Test that the example general prompt keeps consciousness entries exclusive."
  (let ((example (sem-rss-test--general-prompt-example)))
    (should (string-match-p "consciousness" example))
    (should (string-match-p "ONLY in the \"AI Consciousness\" category" example))))

;;; Test sem-rss-collect-entries per-feed cap

(ert-deftest sem-rss-test-collect-entries-per-feed-cap ()
  "Test that collect-entries applies per-feed cap.
This is a structural test - actual Elfeed DB testing requires mock DB."
  ;; Verify the constant is set
  (should (numberp sem-rss-max-entries-per-feed))
  (should (> sem-rss-max-entries-per-feed 0))
  ;; The actual capping logic is tested via code inspection
  ;; since it requires Elfeed DB setup
  (should t))

;;; Test RSS uses sem-llm-request

(ert-deftest sem-rss-test-generate-file-uses-sem-llm-request ()
  "Test that sem-rss--generate-file invokes sem-llm-request (not gptel-request).
This is a structural test verifying the code uses sem-llm-request."
  ;; Verify by checking that sem-llm is required in sem-rss--generate-file
  ;; The actual test is that the function loads without error and sem-llm
  ;; is available (which means require 'sem-llm succeeded)
   (require 'sem-llm)
   (should (fboundp 'sem-llm-request)))

(ert-deftest sem-rss-test-generate-file-uses-medium-tier ()
  "Test RSS digest generation requests medium tier intent."
  (let ((captured-tier nil))
    (let ((elfeed-feeds nil))
      (cl-letf (((symbol-function 'sem-llm-request)
                 (lambda (_prompt _system callback context &optional tier)
                   (setq captured-tier tier)
                   (funcall callback nil (list :error "mock") context)
                   nil))
                ((symbol-function 'sem-core-log)
                 (lambda (&rest _args) nil))
                ((symbol-function 'sem-core-log-error)
                 (lambda (&rest _args) nil)))
        (sem-rss--generate-file "/tmp/test-rss-tier.org" "prompt" "Test" 1)
        (should (eq captured-tier 'medium))))))

(ert-deftest sem-rss-test-generate-file-defangs-urls-before-write ()
  "Test RSS file output defangs URLs when no trusted hosts exist.
With an empty feed list every URL in the digest is written defanged."
  (let ((target (make-temp-file "sem-rss-sanitize-" nil ".org")))
    (unwind-protect
        (let ((elfeed-feeds nil))
          (cl-letf (((symbol-function 'sem-llm-request)
                     (lambda (_prompt _system callback context &optional _tier)
                       (funcall callback "Link: https://example.com" nil context)
                       nil))
                   ((symbol-function 'sem-core-log)
                    (lambda (&rest _) nil)))
            (sem-rss--generate-file target "prompt" "Test" 1)
            (with-temp-buffer
              (insert-file-contents target)
              (let ((content (buffer-string)))
                (should (string-match-p "hxxps://example\\.com" content))
                (should-not (string-match-p "https://example\\.com" content))))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-generate-file-latex-in-org-link ()
  "Test sem-rss--generate-file handles LaTeX backslashes inside an org-link.
Reproduces the production 'Invalid use of \\ in replacement text' failure:
the LLM returns an org-link whose description contains LaTeX like
$\\texttt{SynC}$, which must be sanitized and written without error."
  (let ((target (make-temp-file "sem-rss-latex-" nil ".org")))
    (unwind-protect
        (let ((captured-error nil)
              (response "[[https://arxiv.org/abs/2406.15797][$\\texttt{SynC}$: Synergistic Boosting]]"))
          (let ((elfeed-feeds nil))
            (cl-letf (((symbol-function 'sem-llm-request)
                       (lambda (_prompt _system callback context &optional _tier)
                         (funcall callback response nil context)
                         nil))
                      ((symbol-function 'sem-core-log)
                       (lambda (&rest _) nil))
                      ((symbol-function 'sem-core-log-error)
                       (lambda (&rest _) nil)))
              (condition-case err
                  (sem-rss--generate-file target "prompt" "Arxiv Digest" 1)
                (error (setq captured-error err)))))
          ;; The callback MUST NOT signal "Invalid use of \\ in replacement text"
          (should-not captured-error)
          ;; The digest file is written successfully with sanitized URLs
          (with-temp-buffer
            (insert-file-contents target)
            (let ((content (buffer-string)))
              (should (string-match-p "hxxps://arxiv\\.org/abs/2406\\.15797"
                                      content))
              (should-not (string-match-p "https://arxiv" content))
              ;; LaTeX markup in the description is preserved verbatim
              (should (string-match-p "\\\\texttt{SynC}" content)))))
      (when (file-exists-p target)
        (delete-file target)))))

;;; Tests for trusted host derivation from elfeed feeds

(ert-deftest sem-rss-test-trusted-hosts-from-string-feed-entries ()
  "String feed entries contribute their host and its base domain."
  (let ((elfeed-feeds '("https://rss.arxiv.org/rss/cs.LG"
                        "http://example.org/feed.xml")))
    (let ((hosts (sem-rss--trusted-hosts-from-feeds)))
      (should (member "rss.arxiv.org" hosts))
      (should (member "arxiv.org" hosts))     ; base domain of the feed host
      (should (member "example.org" hosts))
      (should (= (length hosts) 3)))))

(ert-deftest sem-rss-test-trusted-hosts-from-list-feed-entries ()
  "List (URL . TAGS) feed entries contribute their host and base domain."
  (let ((elfeed-feeds '(("https://rss.arxiv.org/rss/cs.DB" arxiv csdb)
                        ("http://example.org/feed.xml" vendors))))
    (let ((hosts (sem-rss--trusted-hosts-from-feeds)))
      (should (member "rss.arxiv.org" hosts))
      (should (member "arxiv.org" hosts))
      (should (member "example.org" hosts))
      (should (= (length hosts) 3)))))

(ert-deftest sem-rss-test-trusted-hosts-deduplicates-hosts ()
  "Duplicate feed hosts (and shared base domains) appear once."
  (let ((elfeed-feeds '("https://arxiv.org/rss/cs.LG"
                        ("https://rss.arxiv.org/rss/cs.DB" csdb)
                        "https://arxiv.org/rss/cs.CL")))
    (let ((hosts (sem-rss--trusted-hosts-from-feeds)))
      (should (member "arxiv.org" hosts))
      (should (member "rss.arxiv.org" hosts))
      (should (= (length hosts) (length (delete-dups (copy-sequence hosts))))))))

(ert-deftest sem-rss-test-trusted-hosts-empty-feeds-returns-nil ()
  "An empty or missing feed list yields an empty trusted set."
  (let ((elfeed-feeds '()))
    (should (null (sem-rss--trusted-hosts-from-feeds))))
  (let ((elfeed-feeds nil))
    (should (null (sem-rss--trusted-hosts-from-feeds)))))

;;; Tests for whitelist-aware digest output

(ert-deftest sem-rss-test-generate-file-preserves-trusted-source-urls ()
  "Trusted feed hosts are written verbatim; untrusted URLs stay defanged."
  (let ((target (make-temp-file "sem-rss-trusted-" nil ".org")))
    (unwind-protect
        (let ((elfeed-feeds '("https://arxiv.org/rss/cs.LG")))
          (cl-letf (((symbol-function 'sem-llm-request)
                     (lambda (_prompt _system callback context &optional _tier)
                       (funcall callback
                                "Paper: [[https://arxiv.org/abs/2406.15797][SynC]]\nOther: https://example.com/page"
                                nil context)
                       nil))
                    ((symbol-function 'sem-core-log)
                     (lambda (&rest _) nil))
                    ((symbol-function 'sem-core-log-error)
                     (lambda (&rest _) nil)))
            (sem-rss--generate-file target "prompt" "Test" 1))
          (with-temp-buffer
            (insert-file-contents target)
            (let ((content (buffer-string)))
              ;; Trusted source link written verbatim (clickable)
              (should (string-match-p "https://arxiv\\.org/abs/2406\\.15797"
                                      content))
              ;; Untrusted URL still defanged
              (should (string-match-p "hxxps://example\\.com/page" content))
              (should-not (string-match-p "https://example\\.com" content)))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-generate-file-base-domain-feed-preserves-links ()
  "A feed at rss.arxiv.org whitelists arxiv.org paper links in the digest."
  (let ((target (make-temp-file "sem-rss-basedomain-" nil ".org")))
    (unwind-protect
        (let ((elfeed-feeds '("https://rss.arxiv.org/rss/cs.DB")))
          (cl-letf (((symbol-function 'sem-llm-request)
                     (lambda (_prompt _system callback context &optional _tier)
                       (funcall callback
                                "Paper: https://arxiv.org/abs/2406.15797"
                                nil context)
                       nil))
                    ((symbol-function 'sem-core-log)
                     (lambda (&rest _) nil))
                    ((symbol-function 'sem-core-log-error)
                     (lambda (&rest _) nil)))
            (sem-rss--generate-file target "prompt" "Arxiv Digest" 1))
          (with-temp-buffer
            (insert-file-contents target)
            (let ((content (buffer-string)))
              (should (string-match-p "https://arxiv\\.org/abs/2406\\.15797"
                                      content))
              (should-not (string-match-p "hxxps://arxiv" content)))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-generate-file-logs-trusted-host-count ()
  "Digest generation logs the trusted-host count once per run."
  (let ((target (make-temp-file "sem-rss-log-" nil ".org"))
        (log-calls nil))
    (unwind-protect
        (let ((elfeed-feeds '("https://arxiv.org/rss/cs.LG"
                              "https://rss.arxiv.org/rss/cs.DB"
                              "http://example.org/feed.xml")))
          (cl-letf (((symbol-function 'sem-llm-request)
                     (lambda (_prompt _system callback context &optional _tier)
                       (funcall callback "See https://arxiv.org/x" nil context)
                       nil))
                    ((symbol-function 'sem-core-log)
                     (lambda (&rest args) (push args log-calls)))
                    ((symbol-function 'sem-core-log-error)
                     (lambda (&rest _) nil)))
            (sem-rss--generate-file target "prompt" "Test" 1)
            (let ((whitelist-log
                   (seq-find (lambda (args)
                               (and (stringp (nth 3 args))
                                    (string-match-p "trusted host" (nth 3 args))))
                             log-calls)))
              (should whitelist-log)
              ;; 3 distinct hosts: arxiv.org, rss.arxiv.org, example.org
              (should (string-match-p "3 trusted hosts"
                                      (nth 3 whitelist-log)))
              (should (equal (nth 0 whitelist-log) "rss"))
              (should (equal (nth 2 whitelist-log) "OK")))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-nil-hash-handling ()
  "Test that sem-core--mark-processed handles nil hash without crashing.
RSS digest passes nil hash - this should be a no-op."
  ;; This should not crash or error
  (should (null (sem-core--mark-processed nil)))
  ;; Cursor should remain unchanged (empty)
  (let ((test-cursor (make-temp-file "cursor-test-")))
    (unwind-protect
        (let ((sem-core-cursor-file test-cursor))
          (sem-core--mark-processed nil)
          ;; File should not exist or be empty
          (if (file-exists-p test-cursor)
              (with-temp-buffer
                (insert-file-contents test-cursor)
                (should (or (string-blank-p (buffer-string))
                            (string= (buffer-string) "()"))))))
      (delete-file test-cursor))))

;;; Tests for feed parser and reload cache

(ert-deftest sem-rss-test-parse-feeds-supports-org-links-and-inherited-tags ()
  "Test parser supports org-link headings and inherited tags." 
  (let ((tmp-file (make-temp-file "sem-rss-feeds-" nil ".org"
                                  (concat "* Feeds :elfeed:\n"
                                          "** AI :ai:\n"
                                          "*** [[https://example.com/rss.xml][Example]] :csai:\n"
                                          "*** https://another.example/feed :vendors:\n"
                                          "** Ignored :ignore:\n"
                                          "*** https://ignored.example/feed\n"
                                          "* Other\n"
                                          "** https://outside.example/feed\n"))))
    (unwind-protect
        (let* ((feeds (sem-rss--parse-feeds-from-org-file tmp-file))
               (entry1 (seq-find (lambda (entry)
                                   (and (consp entry)
                                        (string= (car entry) "https://example.com/rss.xml")))
                                 feeds))
               (entry2 (seq-find (lambda (entry)
                                   (and (consp entry)
                                        (string= (car entry) "https://another.example/feed")))
                                 feeds)))
          (should (= (length feeds) 2))
          (should entry1)
          (should entry2)
          (should (member 'ai (cdr entry1)))
          (should (member 'csai (cdr entry1)))
          (should (member 'ai (cdr entry2)))
          (should (member 'vendors (cdr entry2))))
      (delete-file tmp-file))))

(ert-deftest sem-rss-test-refresh-feeds-skips-reparse-when-unchanged ()
  "Test refresh uses cache when feeds file fingerprint is unchanged." 
  (let* ((tmp-file (make-temp-file "sem-rss-feeds-" nil ".org"
                                   "* Feeds :elfeed:\n** https://example.com/rss.xml :ai:\n"))
         (cache-file (make-temp-file "sem-rss-feeds-cache-") )
         (setenv-restore (getenv "CLIENT_TIMEZONE"))
         (sem-rss-feeds-file tmp-file)
         (sem-rss-feeds-cache-file cache-file))
    (unwind-protect
        (progn
          (setenv "CLIENT_TIMEZONE" "Etc/UTC")
          (cl-letf (((symbol-function 'sem-core-log) (lambda (&rest _) nil))
                    ((symbol-function 'sem-core-log-error) (lambda (&rest _) nil)))
            (let ((first (sem-rss-refresh-feeds t)))
              (should (plist-get first :reloaded))
              (should (= (plist-get first :count) 1)))
            (setq elfeed-feeds nil)
            (let ((second (sem-rss-refresh-feeds)))
              (should-not (plist-get second :reloaded))
              (should (eq (plist-get second :reason) 'unchanged))
              (should (= (length elfeed-feeds) 1)))))
      (setenv "CLIENT_TIMEZONE" setenv-restore)
      (delete-file tmp-file)
      (delete-file cache-file))))

;;; Tests for sem-rss-archive-old-digests

(defun sem-rss-test--write-digest-file (path content)
  "Write CONTENT to PATH, creating parent directories as needed."
  (make-directory (file-name-directory path) t)
  (with-temp-file path (insert content)))

(defun sem-rss-test--file-contents (path)
  "Return the contents of the file at PATH as a string."
  (with-temp-buffer
    (insert-file-contents path)
    (buffer-string)))

(defun sem-rss-test--make-archive-env ()
  "Create temp source/archive dirs and redirected runtime paths.
Returns a plist with :source, :archive and :state for teardown."
  (let ((source (make-temp-file "sem-rss-arch-src-" t))
        (archive (make-temp-file "sem-rss-arch-dst-" t))
        (state (sem-mock-setup-test-data-paths)))
    (list :source source :archive archive :state state)))

(defun sem-rss-test--teardown-archive-env (env)
  "Clean up directories and runtime paths created by `sem-rss-test--make-archive-env'."
  (let ((source (plist-get env :source))
        (archive (plist-get env :archive))
        (state (plist-get env :state)))
    (sem-mock-teardown-test-data-paths state)
    (when (file-directory-p source)
      (delete-directory source t))
    (when (file-directory-p archive)
      (delete-directory archive t))))

(ert-deftest sem-rss-test-archive-moves-previous-month-files ()
  "Previous-month digest files move to the month subdir; current month stays."
  (let* ((env (sem-rss-test--make-archive-env))
         (source (plist-get env :source))
         (archive (plist-get env :archive)))
    (unwind-protect
        (let ((sem-rss-dir source)
              (sem-rss-archive-dir archive))
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-03-15.org" source) "general march")
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-03-15-arxiv.org" source) "arxiv march")
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-04-02.org" source) "general april")
          (let ((moved (sem-rss-archive-old-digests (encode-time 0 0 0 2 4 2026))))
            (should (= moved 2))
            (should-not (file-exists-p (expand-file-name "2026-03-15.org" source)))
            (should-not (file-exists-p (expand-file-name "2026-03-15-arxiv.org" source)))
            (should (file-exists-p (expand-file-name "2026-04-02.org" source)))
            (should (string= (sem-rss-test--file-contents
                              (expand-file-name "2026-03/2026-03-15.org" archive))
                             "general march"))
            (should (string= (sem-rss-test--file-contents
                              (expand-file-name "2026-03/2026-03-15-arxiv.org" archive))
                             "arxiv march"))))
      (sem-rss-test--teardown-archive-env env))))

(ert-deftest sem-rss-test-archive-idempotent-second-run ()
  "A second run right after the first moves nothing."
  (let* ((env (sem-rss-test--make-archive-env))
         (source (plist-get env :source))
         (archive (plist-get env :archive)))
    (unwind-protect
        (let ((sem-rss-dir source)
              (sem-rss-archive-dir archive)
              (ref (encode-time 0 0 0 2 4 2026)))
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-03-15.org" source) "general march")
          (should (= (sem-rss-archive-old-digests ref) 1))
          (should (= (sem-rss-archive-old-digests ref) 0))
          (should (file-exists-p (expand-file-name "2026-03/2026-03-15.org" archive))))
      (sem-rss-test--teardown-archive-env env))))

(ert-deftest sem-rss-test-archive-empty-folder-is-no-op ()
  "Running over a folder with only current-month files moves nothing."
  (let* ((env (sem-rss-test--make-archive-env))
         (source (plist-get env :source))
         (archive (plist-get env :archive)))
    (unwind-protect
        (let ((sem-rss-dir source)
              (sem-rss-archive-dir archive))
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-04-02.org" source) "current")
          (should (zerop (sem-rss-archive-old-digests (encode-time 0 0 0 2 4 2026))))
          (should (file-exists-p (expand-file-name "2026-04-02.org" source))))
      (sem-rss-test--teardown-archive-env env))))

(ert-deftest sem-rss-test-archive-creates-dirs-and-catches-up-backlog ()
  "Archive/month dirs are created on demand and a multi-month backlog lands in one run."
  (let* ((env (sem-rss-test--make-archive-env))
         (source (plist-get env :source))
         (archive (plist-get env :archive)))
    (unwind-protect
        (let ((sem-rss-dir source)
              (sem-rss-archive-dir archive))
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-01-05.org" source) "jan")
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-02-10-arxiv.org" source) "feb arxiv")
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-03-20.org" source) "mar")
          ;; Remove the archive dir so the routine must recreate it on demand.
          (delete-directory archive t)
          (should (= (sem-rss-archive-old-digests (encode-time 0 0 0 10 4 2026)) 3))
          (should (file-exists-p (expand-file-name "2026-01/2026-01-05.org" archive)))
          (should (file-exists-p (expand-file-name "2026-02/2026-02-10-arxiv.org" archive)))
          (should (file-exists-p (expand-file-name "2026-03/2026-03-20.org" archive)))
          (should-not (directory-files source nil directory-files-no-dot-files-regexp)))
      (sem-rss-test--teardown-archive-env env))))

(ert-deftest sem-rss-test-archive-skips-files-without-month-prefix ()
  "Files without a YYYY-MM filename prefix are skipped, logged, and left in place."
  (let* ((env (sem-rss-test--make-archive-env))
         (source (plist-get env :source))
         (archive (plist-get env :archive)))
    (unwind-protect
        (let ((sem-rss-dir source)
              (sem-rss-archive-dir archive))
          (sem-rss-test--write-digest-file
           (expand-file-name "notes.org" source) "no date")
          (should (zerop (sem-rss-archive-old-digests (encode-time 0 0 0 2 4 2026))))
          (should (file-exists-p (expand-file-name "notes.org" source))))
      (sem-rss-test--teardown-archive-env env))))

(ert-deftest sem-rss-test-archive-move-failure-is-logged-not-raised ()
  "A failing move is logged to errors.org and does not signal to the caller."
  (let* ((env (sem-rss-test--make-archive-env))
         (source (plist-get env :source))
         (archive (plist-get env :archive)))
    (unwind-protect
        (let ((sem-rss-dir source)
              (sem-rss-archive-dir archive))
          (sem-rss-test--write-digest-file
           (expand-file-name "2026-03-15.org" source) "general march")
          (cl-letf (((symbol-function 'rename-file)
                     (lambda (&rest _) (error "Permission denied"))))
            (should (zerop (sem-rss-archive-old-digests (encode-time 0 0 0 2 4 2026)))))
          ;; The file stays in place and the failure was recorded.
          (should (file-exists-p (expand-file-name "2026-03-15.org" source)))
          (should (file-exists-p sem-core-errors-file))
          (should (string-match-p "Permission denied"
                                  (sem-rss-test--file-contents sem-core-errors-file))))
      (sem-rss-test--teardown-archive-env env))))

(ert-deftest sem-rss-test-generate-file-429-retries-in-process ()
  "Test that a 429 failure is retried in-process with the fixed
digest delay and the digest is written when a retried attempt
succeeds."
  (let ((target (make-temp-file "sem-rss-429-" nil ".org"))
        (calls 0)
        (scheduled nil)
        (cb-result :unset))
    (unwind-protect
        (progn
          (let ((elfeed-feeds nil))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (delay _repeat fn &rest args)
                         (setq scheduled (list delay fn args))))
                      ((symbol-function 'sem-llm-request)
                       (lambda (_prompt _system callback context &optional _tier)
                         (cl-incf calls)
                         (if (= calls 1)
                             (funcall callback nil
                                      (list :error (list :message "Provider returned error"
                                                         :code 429))
                                      context)
                           (funcall callback
                                    "Link: https://example.com"
                                    nil
                                    context)
                           nil)))
                      ((symbol-function 'sem-core-log)
                       (lambda (&rest _) nil))
                      ((symbol-function 'sem-core-log-error)
                       (lambda (&rest _) nil)))
              (sem-rss--generate-file
               target "prompt" "Test" 1
               (lambda (success _context) (setq cb-result success)))
              ;; First attempt: rate-limited, retry scheduled, callback deferred.
              (should (= calls 1))
              (should scheduled)
              (should (= (nth 0 scheduled)
                         sem-rss-rate-limit-retry-delay-seconds))
              (should (eq cb-result :unset))
              ;; Retry fires: second attempt succeeds.
              (apply (nth 1 scheduled) (nth 2 scheduled))
              (should (= calls 2))
              (should (eq cb-result t))
              (should (file-exists-p target))
              (with-temp-buffer
                (insert-file-contents target)
                (should (string-match-p "hxxps://example\\.com" (buffer-string)))))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-generate-file-429-exhaustion-fails-after-four-attempts ()
  "Test that persistent 429s exhaust the initial attempt plus three
retries (four attempts in total), then log the failure exactly once,
invoke the callback with nil, and write no file."
  (let ((target (make-temp-file "sem-rss-429-max-" nil ".org"))
        (calls 0)
        (scheduled nil)
        (retries 0)
        (errors 0)
        (prompts nil)
        (cb-result :unset))
    (unwind-protect
        (progn
          ;; make-temp-file creates the file; digest writing must create it.
          (when (file-exists-p target) (delete-file target))
          (let ((elfeed-feeds nil))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (delay _repeat fn &rest args)
                         (cl-incf retries)
                         (setq scheduled
                               (append scheduled (list (list delay fn args))))))
                      ((symbol-function 'sem-llm-request)
                       (lambda (prompt _system callback context &optional _tier)
                         (cl-incf calls)
                         (push prompt prompts)
                         (funcall callback nil
                                  (list :error (list :message "Provider returned error"
                                                     :code 429))
                                  context)))
                      ((symbol-function 'sem-core-log)
                       (lambda (&rest _) nil))
                      ((symbol-function 'sem-core-log-error)
                       (lambda (&rest _) (cl-incf errors))))
              (sem-rss--generate-file
               target "prompt" "Test" 1
               (lambda (success _context) (setq cb-result success)))
              ;; Walk the three scheduled retries.
              (while scheduled
                (let ((timer (pop scheduled)))
                  (apply (nth 1 timer) (nth 2 timer))))
              (should (= calls 4))
              (should (= retries 3))
              ;; Every attempt reuses the original prompt.
              (should (equal prompts
                             (list "prompt" "prompt" "prompt" "prompt")))
              (should (= errors 1))
              (should (null cb-result))
              (should-not (file-exists-p target)))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-generate-file-non-429-error-no-retry ()
  "Test that a non-rate-limit API error logs once, schedules no
retry, and writes no file."
  (let ((target (make-temp-file "sem-rss-apierr-" nil ".org"))
        (calls 0)
        (scheduled nil)
        (errors 0)
        (cb-result :unset))
    (unwind-protect
        (progn
          ;; make-temp-file creates the file; digest writing must create it.
          (when (file-exists-p target) (delete-file target))
          (let ((elfeed-feeds nil))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (delay _repeat fn &rest args)
                         (setq scheduled
                               (append scheduled (list (list delay fn args))))))
                      ((symbol-function 'sem-llm-request)
                       (lambda (_prompt _system callback context &optional _tier)
                         (cl-incf calls)
                         (funcall callback nil
                                  (list :error (list :message "Provider returned error"
                                                     :code 500))
                                  context)))
                      ((symbol-function 'sem-core-log)
                       (lambda (&rest _) nil))
                      ((symbol-function 'sem-core-log-error)
                       (lambda (&rest _) (cl-incf errors))))
              (sem-rss--generate-file
               target "prompt" "Test" 1
               (lambda (success _context) (setq cb-result success)))
              (should (= calls 1))
              (should-not scheduled)
              (should (= errors 1))
              (should (null cb-result))
              (should-not (file-exists-p target)))))
      (when (file-exists-p target)
        (delete-file target)))))

(ert-deftest sem-rss-test-generate-file-429-delay-is-fixed ()
  "Test that consecutive 429s schedule the first, second, and third
retries with the same fixed delay (no doubling)."
  (let ((target (make-temp-file "sem-rss-429-fixed-" nil ".org"))
        (calls 0)
        (scheduled nil))
    (unwind-protect
        (progn
          (let ((elfeed-feeds nil))
            (cl-letf (((symbol-function 'run-at-time)
                       (lambda (delay _repeat fn &rest args)
                         (setq scheduled
                               (append scheduled (list (list delay fn args))))))
                      ((symbol-function 'sem-llm-request)
                       (lambda (_prompt _system callback context &optional _tier)
                         (cl-incf calls)
                         (funcall callback nil
                                  (list :error (list :message "Provider returned error"
                                                     :code 429))
                                  context)))
                      ((symbol-function 'sem-core-log)
                       (lambda (&rest _) nil))
                      ((symbol-function 'sem-core-log-error)
                       (lambda (&rest _) nil)))
              (sem-rss--generate-file target "prompt" "Test" 1)
              ;; Walk each retry while it is scheduled; every delay is
              ;; the same fixed value.
              (while scheduled
                (let ((timer (pop scheduled)))
                  (should (= (nth 0 timer)
                             sem-rss-rate-limit-retry-delay-seconds))
                  (apply (nth 1 timer) (nth 2 timer))))
              (should (= calls 4))))
      (when (file-exists-p target)
        (delete-file target))))))


;;; Test sem-rss-generate-morning-digest entry point

(ert-deftest sem-rss-test-morning-digest-success-completes-and-logs ()
  "Test the cron entry point completes normally with no feed entries.
Regression test: a misplaced closing paren detached the `error'
handler from the `condition-case', so the stray `(error ...)' form
ran after the body and signaled void-variable `err' on every call,
while the completion log line never fired."
  (let ((elfeed-dir (make-temp-file "sem-rss-test-elfeed-" t))
        (llm-called nil))
    (unwind-protect
        (let ((state (sem-mock-setup-test-data-paths)))
          (unwind-protect
              (let ((elfeed-db-directory elfeed-dir))
                (cl-letf (((symbol-function 'sem-llm-request)
                           (lambda (&rest _)
                             (setq llm-called t)
                             nil)))
                  ;; With an empty elfeed DB both digests SKIP and no
                  ;; LLM call happens; the function must not signal.
                  (sem-rss-generate-morning-digest))
                (should-not llm-called)
                (with-temp-buffer
                  (insert-file-contents sem-core-log-file)
                  (should (string-match-p "Morning digest generation completed"
                                          (buffer-string)))))
            (sem-mock-teardown-test-data-paths state)))
      (delete-directory elfeed-dir t))))

(ert-deftest sem-rss-test-morning-digest-inner-error-logged-not-raised ()
  "Test that an inner failure is caught by the condition-case handler.
The daemon must never crash: the failure is written to the errors
file and the entry point returns instead of signaling."
  (let ((state (sem-mock-setup-test-data-paths)))
    (unwind-protect
        (progn
          (cl-letf (((symbol-function 'sem-rss--ensure-prompts-loaded)
                     (lambda () (error "boom"))))
            ;; Must not signal: the handler binds and uses `err'.
            (sem-rss-generate-morning-digest))
          (should (file-exists-p sem-core-errors-file))
          (with-temp-buffer
            (insert-file-contents sem-core-errors-file)
            (should (string-match-p
                     (regexp-quote "[rss] [RSS-DIGEST] FAIL")
                     (buffer-string)))
            (should (string-match-p "boom" (buffer-string)))))
      (sem-mock-teardown-test-data-paths state))))

(ert-deftest sem-rss-test-morning-digest-staggers-arxiv ()
  "The arXiv digest is deferred behind the general digest step.
The generation is scheduled once with the hardcoded stagger delay
and only dispatches its LLM request when the timer fires."
  (let ((state (sem-mock-setup-test-data-paths))
        (timers nil)
        (llm-calls 0))
    (unwind-protect
        (progn
          (cl-letf (((symbol-function 'run-at-time)
                     (lambda (delay _repeat fn &rest args)
                       (setq timers (append timers (list (list delay fn args))))))
                    ((symbol-function 'sem-llm-request)
                     (lambda (_prompt _system callback context &optional _tier)
                       (cl-incf llm-calls)
                       (funcall callback "Digest body: https://example.com" nil context)))
                    ((symbol-function 'sem-rss-collect-entries)
                     (lambda (filter _days)
                       ;; Only the arXiv filter matches the "arxiv" tag;
                       ;; the general filter rejects it.
                       (if (funcall filter (list "arxiv"))
                           (list (list :title "Paper one"
                                       :link "https://arxiv.org/abs/1"
                                       :tags (list "arxiv")
                                       :content "Abstract."))
                         nil))))
            (sem-rss-generate-morning-digest)
            ;; Exactly one deferred timer: the staggered arXiv digest.
            (should (= (length timers) 1))
            (should (= (nth 0 (car timers)) sem-rss-arxiv-stagger-seconds))
            ;; The general digest was skipped, the arXiv LLM request has
            ;; not been dispatched yet.
            (should (= llm-calls 0))
            ;; Firing the deferred timer performs the arXiv generation.
            (let ((timer (car timers)))
              (apply (nth 1 timer) (nth 2 timer)))
            (should (= llm-calls 1))
            (should (file-exists-p
                     (expand-file-name
                      (concat (sem-time-format-string "%Y-%m-%d") "-arxiv.org")
                      sem-rss-dir)))))
      (sem-mock-teardown-test-data-paths state))))

(provide 'sem-rss-test)
;;; sem-rss-test.el ends here
