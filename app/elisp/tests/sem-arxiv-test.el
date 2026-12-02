;;; sem-arxiv-test.el --- Tests for sem-arxiv.el -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Tests for arXiv URL recognition, the CLI job queue and runner, node
;; finalization, the capture pipeline and its integration with url-capture
;; and the router.  No network: the CLI is stubbed or replaced by a local
;; shell script.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'org-element)
(require 'sem-mock)
(require 'sem-arxiv)
(require 'sem-router)

(defconst sem-arxiv-test--llm-node
  (concat ":PROPERTIES:\n:ID: 11111111-2222-3333-4444-555555555555\n:END:\n"
          "#+title: Short name\n"
          "#+ROAM_REFS: https://arxiv.org/abs/2401.12345\n"
          "#+filetags: :article:\n\n"
          "* Summary\nSource: [[https://arxiv.org/abs/2401.12345][https://arxiv.org/abs/2401.12345]]\n"
          "A join paper.\n\n* Contributions\n- Fast joins\n\n* Notes\nNone.\n")
  "A valid LLM response for the mock paper.")

(defmacro sem-arxiv-test--with-env (&rest body)
  "Run BODY with temp log files, a temp notes root and a reset queue."
  (declare (indent 0))
  `(let* ((notes-dir (make-temp-file "sem-arxiv-notes-" t))
          (state (sem-mock-setup-test-data-paths)))
     (sem-mock-arxiv-reset)
     (unwind-protect
         (cl-letf (((symbol-function 'sem-paths-resolve)
                    (lambda ()
                      (list :repository-root (file-name-as-directory notes-dir)
                            :notes-root (file-name-as-directory notes-dir))))
                   ((symbol-function 'org-roam-db-sync) #'ignore)
                   ((symbol-function 'sem-url-capture--get-umbrella-nodes) (lambda () nil))
                   ((symbol-function 'executable-find)
                    (lambda (name &optional _remote)
                      (if (equal name sem-arxiv-executable) "/usr/bin/sem-arxiv"
                        (locate-file name exec-path nil 'file-executable-p)))))
           ,@body)
       (sem-mock-arxiv-reset)
       (sem-mock-teardown-test-data-paths state)
       (delete-directory notes-dir t))))

(defun sem-arxiv-test--export-block-value (text)
  "Return the unescaped value of the first export block in org TEXT."
  (with-temp-buffer
    (insert text)
    (org-mode)
    (org-element-map (org-element-parse-buffer) 'export-block
      (lambda (block) (org-element-property :value block))
      nil t)))

;;; URL recognition

(ert-deftest sem-arxiv-test-url-p ()
  "arXiv URLs are recognized in all forms; others are not."
  (dolist (case '(("https://arxiv.org/pdf/2401.12345v2" . "2401.12345")
                  ("https://arxiv.org/pdf/2401.12345v2.pdf" . "2401.12345")
                  ("http://arxiv.org/abs/2401.12345" . "2401.12345")
                  ("https://www.arxiv.org/html/2401.1234v1/" . "2401.1234")
                  ("https://export.arxiv.org/abs/2401.12345?context=cs" . "2401.12345")
                  ("http://arxiv.org/abs/hep-th/9901001v1" . "hep-th/9901001")
                  ("https://arxiv.org/abs/math.GT/0309136" . "math.GT/0309136")
                  ("https://arxiv.org/e-print/cond-mat/0101001" . "cond-mat/0101001")))
    (should (equal (sem-arxiv-url-p (car case)) (cdr case))))
  (dolist (url '("https://example.com/paper.pdf" "https://arxiv.org/list/cs.DB/recent"
                 "https://notarxiv.org/abs/2401.12345" "https://ARXIV.org/abs/2401.12345x" nil))
    (should-not (sem-arxiv-url-p url))))

(ert-deftest sem-arxiv-test-max-chars-from-env ()
  "ARXIV_MAX_CHARS is read at call time with a 200000 default."
  (let ((process-environment (cons "ARXIV_MAX_CHARS=1234" process-environment)))
    (should (= (sem-arxiv-max-chars) 1234)))
  (let ((process-environment (cons "ARXIV_MAX_CHARS" process-environment)))
    (should (= (sem-arxiv-max-chars) 200000))))

;;; Job queue

(ert-deftest sem-arxiv-test-queue-one-at-a-time-with-spacing ()
  "Jobs run one at a time and starts are at least 3 seconds apart."
  (sem-mock-arxiv-reset)
  (let ((now 1000.0)
        (scheduled nil)
        (started nil)
        (dones nil))
    (unwind-protect
        (cl-letf (((symbol-function 'float-time) (lambda (&rest _) now))
                  ((symbol-function 'run-at-time)
                   (lambda (delay _repeat fn &rest _args)
                     ;; Ignore Emacs-internal timers (named functions).
                     (unless (symbolp fn) (push (cons delay fn) scheduled))
                     'fake-timer)))
          (sem-arxiv--enqueue (lambda (done) (push 'a started) (push done dones)))
          (sem-arxiv--enqueue (lambda (done) (push 'b started) (push done dones)))
          ;; First starts at once; second waits for the slot.
          (should (equal started '(a)))
          (should-not scheduled)
          ;; Releasing after 1s: second must wait the remaining 2s.
          (setq now 1001.0)
          (funcall (car dones))
          (should (equal started '(a)))
          (should (= (caar scheduled) 2.0))
          ;; Calling DONE twice is harmless.
          (funcall (car (last dones)))
          (setq now 1003.0)
          (funcall (cdar scheduled))
          (should (equal started '(b a))))
      (sem-mock-arxiv-reset))))

(ert-deftest sem-arxiv-test-queue-releases-slot-when-job-signals ()
  "A job that signals does not block the queue."
  (sem-arxiv-test--with-env
    (let ((now 1000.0) (scheduled nil) (ran nil))
      (cl-letf (((symbol-function 'float-time) (lambda (&rest _) now))
                ((symbol-function 'run-at-time)
                 (lambda (_delay _repeat fn &rest _args)
                   (unless (symbolp fn) (push fn scheduled))
                   'fake-timer)))
        (sem-arxiv--enqueue (lambda (_done) (error "boom")))
        (sem-arxiv--enqueue (lambda (done) (setq ran t) (funcall done)))
        (should-not sem-arxiv--busy)
        (should (= (length scheduled) 1))
        (setq now 1003.0)
        (funcall (car scheduled)))
      (should ran)
      (should-not sem-arxiv--busy)
      (should-not sem-arxiv--queue))))

;;; CLI runner (local fake executable)

(defun sem-arxiv-test--run-fake-cli (script)
  "Run `sem-arxiv--fetch-async' against a fake CLI with shell SCRIPT body."
  (let* ((dir (make-temp-file "sem-arxiv-bin-" t))
         (bin (expand-file-name "sem-arxiv" dir))
         (result nil))
    (unwind-protect
        (progn
          (with-temp-file bin (insert "#!/bin/sh\n" script "\n"))
          (set-file-modes bin #o755)
          (let ((exec-path (cons dir exec-path))
                (sem-arxiv-executable bin))
            (sem-arxiv--fetch-async "https://arxiv.org/abs/2401.12345" 5
                                    (lambda (r) (setq result r)))
            (with-timeout (5 (error "fake CLI did not finish"))
              (while (not result) (accept-process-output nil 0.05)))))
      (delete-directory dir t))
    result))

(ert-deftest sem-arxiv-test-fetch-async-success-parses-json ()
  "Exit 0 delivers the parsed paper plist."
  (let ((result (sem-arxiv-test--run-fake-cli
                 "echo '{\"id\": \"2401.12345\", \"categories\": [\"cs.DB\"], \"doi\": null, \"truncated\": false}'")))
    (should (equal (plist-get (plist-get result :paper) :id) "2401.12345"))
    (should (equal (plist-get (plist-get result :paper) :categories) '("cs.DB")))
    (should-not (plist-get (plist-get result :paper) :doi))))

(ert-deftest sem-arxiv-test-fetch-async-exit-codes ()
  "Exit 2 is invalid input with the stderr message; exit 1 is transient."
  (let ((invalid (sem-arxiv-test--run-fake-cli "echo 'sem-arxiv: paper not found: x' >&2; exit 2"))
        (transient (sem-arxiv-test--run-fake-cli "exit 1"))
        (garbage (sem-arxiv-test--run-fake-cli "echo not-json")))
    (should (eq (plist-get invalid :kind) 'invalid-input))
    (should (string-match-p "paper not found" (plist-get invalid :message)))
    (should (eq (plist-get transient :kind) 'transient))
    (should (eq (plist-get garbage :kind) 'transient))))

;;; Finalization

(ert-deftest sem-arxiv-test-finalize-sets-deterministic-fields ()
  "Title, refs, filetags, source line and properties come from the paper."
  (let ((out (sem-arxiv--finalize sem-arxiv-test--llm-node (sem-mock-arxiv-paper))))
    (should (string-match-p "^#\\+title: A Fast Join Algorithm$" out))
    (should-not (string-match-p "Short name" out))
    (should (string-match-p "^#\\+ROAM_REFS: https://arxiv.org/abs/2401.12345$" out))
    (should (string-match-p "^#\\+filetags: :paper:arxiv_cs_DB:arxiv_physics_soc_ph:$" out))
    (should-not (string-match-p ":article:" out))
    (should (string-match-p "^:ARXIV_ID: 2401.12345$" out))
    (should (string-match-p "^:ARXIV_PRIMARY: cs.DB$" out))
    (should (string-match-p "^:AUTHORS: Ada Lovelace; Jürgen Müller$" out))
    (should (string-match-p "^:DOI: 10.1145/1234.5678$" out))
    ;; Properties stay inside the top drawer.
    (should (< (string-match ":DOI:" out) (string-match "^:END:" out)))))

(ert-deftest sem-arxiv-test-finalize-references-round-trip ()
  "The raw bibliography is stored losslessly in one export block at the end."
  (let* ((paper (sem-mock-arxiv-paper))
         (out (sem-arxiv--finalize sem-arxiv-test--llm-node paper)))
    (should (string-match-p "\n\\* References\n:PROPERTIES:\n:REFS:     raw\n:END:\n#\\+begin_export latex\n" out))
    (should (string-suffix-p "#+end_export\n" out))
    ;; Lines starting with * and #+ are comma-escaped, so no new headline.
    (should (string-match-p "^,\\* starred$" out))
    (should (equal (sem-arxiv-test--export-block-value out)
                   (plist-get paper :bibliography)))
    (with-temp-buffer
      (insert out)
      (org-mode)
      (should (equal (org-element-map (org-element-parse-buffer) 'headline
                       (lambda (h) (org-element-property :raw-value h)))
                     '("Summary" "Contributions" "Notes" "References"))))))

(ert-deftest sem-arxiv-test-finalize-without-bibliography ()
  "No References section without a bibliography; missing keywords are added."
  (let* ((node (replace-regexp-in-string "^#\\+filetags:.*\n" "" sem-arxiv-test--llm-node))
         (out (sem-arxiv--finalize node (sem-mock-arxiv-paper :bibliography nil :doi nil))))
    (should-not (string-match-p "References" out))
    (should-not (string-match-p ":DOI:" out))
    (should (string-match-p "^#\\+title: .*\n#\\+filetags: :paper:" out))))

;;; Prompts

(ert-deftest sem-arxiv-test-system-prompt-math-rules ()
  "The system prompt forbids paper macros and $ math, and asks for \\( \\)."
  (let ((prompt (sem-arxiv--build-system-prompt)))
    (should (string-match-p "MATH RULES" prompt))
    (should (string-match-p (regexp-quote "`\\( ... \\)`") prompt))
    (should (string-match-p (regexp-quote "Never use `$...$`") prompt))
    (should (string-match-p "NEVER use a macro defined by the paper" prompt))
    (should-not (string-match-p (regexp-quote "inline LaTeX `$...$`") prompt))
    ;; The output-language instruction stays the last line.
    (should (string-match-p "OUTPUT LANGUAGE: .*\\'" prompt))))

;;; Pipeline

(ert-deftest sem-arxiv-test-process-saves-paper-node ()
  "End to end with stubs: node saved under the notes root, slug from arXiv title."
  (sem-arxiv-test--with-env
    (let ((saved nil) (context nil) (prompt nil) (tier nil))
      (cl-letf (((symbol-function 'sem-arxiv--fetch-async)
                 (sem-mock-arxiv-fetch-async (list :paper (sem-mock-arxiv-paper))))
                ((symbol-function 'sem-llm-request)
                 (lambda (user-prompt _system callback ctx &optional llm-tier)
                   (setq prompt user-prompt tier llm-tier)
                   (funcall callback sem-arxiv-test--llm-node (list :status "success") ctx))))
        (should (eq (sem-arxiv-process "https://arxiv.org/pdf/2401.12345v2"
                                       (lambda (fp ctx) (setq saved fp context ctx)))
                    t)))
      (should saved)
      (should (string-prefix-p (file-name-as-directory notes-dir) saved))
      (should (string-match-p "a-fast-join-algorithm" saved))
      (should (eq tier 'medium))
      ;; The prompt carries metadata and body but never the bibliography.
      (should (string-match-p "Joins are" prompt))
      (should (string-match-p "Ada Lovelace" prompt))
      (should-not (string-match-p "bibitem" prompt))
      (with-temp-buffer
        (insert-file-contents saved)
        (should (string-match-p ":paper:arxiv_cs_DB:" (buffer-string)))
        (should (string-match-p "#\\+begin_export latex" (buffer-string)))))))

(ert-deftest sem-arxiv-test-process-failure-kinds ()
  "CLI failures map to router failure kinds."
  (dolist (case '(((:kind invalid-input :message "not found") . invalid-input)
                  ((:kind timeout :message "slow") . timeout)
                  ((:kind transient :message "down") . nil)))
    (sem-arxiv-test--with-env
      (let ((called nil) (context nil))
        (cl-letf (((symbol-function 'sem-arxiv--fetch-async)
                   (sem-mock-arxiv-fetch-async (car case)))
                  ((symbol-function 'sem-llm-request)
                   (lambda (&rest _) (error "LLM must not be called"))))
          (sem-arxiv-process "https://arxiv.org/abs/2401.12345"
                             (lambda (fp ctx) (setq called t context ctx) (should-not fp))))
        (should called)
        (should (eq (plist-get context :failure-kind) (cdr case)))))))

(ert-deftest sem-arxiv-test-missing-cli-reports-failure ()
  "Without the CLI the callback fires once with a failure."
  (sem-arxiv-test--with-env
    (let ((calls 0))
      (cl-letf (((symbol-function 'executable-find) (lambda (&rest _) nil)))
        (should-not (sem-arxiv-process "https://arxiv.org/abs/2401.12345"
                                       (lambda (fp _ctx) (should-not fp) (cl-incf calls)))))
      (should (= calls 1)))))

;;; Integration with url-capture and the router

(ert-deftest sem-arxiv-test-url-capture-dispatches-arxiv-urls ()
  "arXiv URLs go to `sem-arxiv-process'; trafilatura is not used for them."
  (let ((arxiv-urls nil) (fetched nil))
    (cl-letf (((symbol-function 'sem-arxiv-process)
               (lambda (url &optional _cb) (push url arxiv-urls) t))
              ((symbol-function 'sem-url-capture--fetch-url-async)
               (lambda (url _timeout _cb) (push url fetched) t)))
      (should (eq (sem-url-capture-process "https://arxiv.org/pdf/2401.12345v2" #'ignore) t))
      (sem-url-capture-process "https://example.com/post" #'ignore))
    (should (equal arxiv-urls '("https://arxiv.org/pdf/2401.12345v2")))
    (should (equal fetched '("https://example.com/post")))))

(ert-deftest sem-arxiv-test-validate-and-save-finalize-error-writes-nothing ()
  "A signalling FINALIZE-FN aborts the save."
  (sem-arxiv-test--with-env
    (should-not (sem-url-capture--validate-and-save
                 sem-arxiv-test--llm-node "https://arxiv.org/abs/2401.12345" nil
                 (lambda (_text) (error "finalize broke"))))
    (should-not (directory-files notes-dir nil "\\.org\\'"))))

(ert-deftest sem-arxiv-test-router-arxiv-tag-detection ()
  ":arxiv: headlines are link headlines."
  (should (equal (sem-router--is-link-headline
                  (list :title "https://arxiv.org/abs/2401.12345" :tags '("arxiv")))
                 "https://arxiv.org/abs/2401.12345")))

(ert-deftest sem-arxiv-test-router-non-arxiv-url-goes-to-dlq ()
  "An :arxiv: headline with a non-arXiv URL is DLQ'd without dispatch."
  (sem-arxiv-test--with-env
    (let ((dlq nil) (dispatched nil))
      (cl-letf (((symbol-function 'sem-router--parse-headlines)
                 (lambda ()
                   (list (list :title "https://example.com/paper" :tags '("arxiv")
                               :link "https://example.com/paper" :body nil :hash "hash-x"))))
                ((symbol-function 'sem-router--is-processed) (lambda (_h) nil))
                ((symbol-function 'sem-core--mark-dlq)
                 (lambda (hash &rest _) (push hash dlq)))
                ((symbol-function 'sem-url-capture-process)
                 (lambda (&rest _) (setq dispatched t))))
        (sem-router-process-inbox))
      (should (equal dlq '("hash-x")))
      (should-not dispatched))))

(ert-deftest sem-arxiv-test-router-invalid-input-goes-to-dlq ()
  "An invalid-input capture failure is DLQ'd without consuming retries."
  (sem-arxiv-test--with-env
    (let ((dlq nil) (retries 0))
      (cl-letf (((symbol-function 'sem-router--parse-headlines)
                 (lambda ()
                   (list (list :title "https://arxiv.org/abs/9999.99999" :tags '("arxiv")
                               :link "https://arxiv.org/abs/9999.99999" :body nil :hash "hash-y"))))
                ((symbol-function 'sem-router--is-processed) (lambda (_h) nil))
                ((symbol-function 'sem-core--mark-dlq)
                 (lambda (hash &rest _) (push hash dlq)))
                ((symbol-function 'sem-core--increment-retry)
                 (lambda (_h) (cl-incf retries)))
                ((symbol-function 'sem-url-capture-process)
                 (lambda (url callback)
                   (funcall callback nil (list :url url :failure-kind 'invalid-input)))))
        (sem-router-process-inbox))
      (should (equal dlq '("hash-y")))
      (should (= retries 0)))))

(provide 'sem-arxiv-test)
;;; sem-arxiv-test.el ends here
