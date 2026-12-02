;;; sem-arxiv.el --- arXiv paper capture for org-roam -*- lexical-binding: t; -*-
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Turns an arXiv link into a `:paper:' org-roam node.  The `sem-arxiv' CLI
;; (app/python/sem-arxiv) fetches metadata and the e-print, prepares the
;; LaTeX body and returns the raw bibliography as JSON.  The LLM writes the
;; prose; code then sets the title, ROAM_REFS, filetags (`paper' plus one
;; `arxiv_<category>' tag per category), metadata properties, and appends
;; the raw bibliography under `* References' in a `#+begin_export latex'
;; block for a later offline pass.
;;
;; `sem-url-capture-process' hands arXiv URLs to `sem-arxiv-process', so the
;; router's retry, DLQ and batch-barrier handling apply unchanged.  At most
;; one CLI process runs at a time, started at least
;; `sem-arxiv-min-start-interval' seconds apart (arXiv terms of use).
;;
;; Privacy: nodes go to the public org-files/ graph like `:link:' nodes; the
;; CLI keeps downloads in memory and writes nothing to disk.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'org)
(require 'org-id)
(require 'org-src)
(require 'subr-x)
(require 'sem-core)
(require 'sem-prompts)
(require 'sem-security)
(require 'sem-url-capture)

;;; Constants

(defconst sem-arxiv-executable "sem-arxiv"
  "Name of the arXiv fetcher CLI.")

(defconst sem-arxiv-min-start-interval 3
  "Minimum number of seconds between two `sem-arxiv' process starts.")

(defconst sem-arxiv-default-max-chars 200000
  "Default character budget for the paper body sent to the LLM.")

(defconst sem-arxiv--url-regexp
  (concat "\\`https?://\\(?:www\\.\\|export\\.\\)?arxiv\\.org/"
          "\\(?:abs\\|pdf\\|html\\|e-print\\|src\\)/"
          "\\([0-9]\\{4\\}\\.[0-9]\\{4,5\\}"
          "\\|[a-z]+\\(?:-[a-z]+\\)*\\(?:\\.[A-Z]\\{2\\}\\)?/[0-9]\\{7\\}\\)"
          "\\(?:v[0-9]+\\)?\\(?:\\.pdf\\)?/?\\(?:[?#].*\\)?\\'")
  "Regexp matching arXiv paper URLs; group 1 is the id without version.
Keep in sync with app/python/sem-arxiv/src/sem_arxiv/ids.py.")

;;; State

(defvar sem-arxiv--queue nil
  "Pending jobs; each is a function of one argument, a DONE function.")

(defvar sem-arxiv--busy nil
  "Non-nil while a queued job holds the `sem-arxiv' slot.")

(defvar sem-arxiv--last-start nil
  "`float-time' of the last job start, or nil.")

(defvar sem-arxiv--pump-timer nil
  "Timer that starts the next job once the start interval has passed.")

;;; Identifiers

(defun sem-arxiv-url-p (url)
  "Return the arXiv id of URL when it is an arXiv paper URL, else nil."
  (when (stringp url)
    (let ((case-fold-search nil))
      (when (string-match sem-arxiv--url-regexp (string-trim url))
        (match-string 1 (string-trim url))))))

(defun sem-arxiv-canonical-url (arxiv-id)
  "Return the canonical abstract URL for ARXIV-ID (no version)."
  (concat "https://arxiv.org/abs/" arxiv-id))

(defun sem-arxiv-max-chars ()
  "Return the body budget from ARXIV_MAX_CHARS, read at call time."
  (let ((val (string-to-number (or (getenv "ARXIV_MAX_CHARS") ""))))
    (if (> val 0) val sem-arxiv-default-max-chars)))

;;; Job queue

(defun sem-arxiv--enqueue (job)
  "Queue JOB, a function called with a DONE function it must call once."
  (setq sem-arxiv--queue (append sem-arxiv--queue (list job)))
  (sem-arxiv--pump))

(defun sem-arxiv--pump ()
  "Start the next queued job when the slot is free and spacing allows."
  (when (and sem-arxiv--queue (not sem-arxiv--busy) (not sem-arxiv--pump-timer))
    (let ((wait (if sem-arxiv--last-start
                    (- sem-arxiv-min-start-interval
                       (- (float-time) sem-arxiv--last-start))
                  0)))
      (if (> wait 0)
          (setq sem-arxiv--pump-timer
                (run-at-time wait nil
                             (lambda ()
                               (setq sem-arxiv--pump-timer nil)
                               (sem-arxiv--pump))))
        (let* ((job (pop sem-arxiv--queue))
               (released nil)
               (done (lambda ()
                       (unless released
                         (setq released t)
                         (setq sem-arxiv--busy nil)
                         (sem-arxiv--pump)))))
          (setq sem-arxiv--busy t)
          (setq sem-arxiv--last-start (float-time))
          (condition-case err
              (funcall job done)
            (error
             (sem-core-log-error "arxiv" "ARXIV-CAPTURE"
                                 (format "Queued job failed: %s" (error-message-string err))
                                 nil nil)
             (funcall done))))))))

;;; CLI

(defun sem-arxiv--parse-output (output)
  "Parse the CLI JSON OUTPUT into a plist with keyword keys."
  (json-parse-string output :object-type 'plist :array-type 'list
                     :null-object nil :false-object nil))

(defun sem-arxiv--fetch-async (url timeout-seconds callback)
  "Run `sem-arxiv fetch URL' asynchronously, killed after TIMEOUT-SECONDS.

CALLBACK is called exactly once with a plist: :paper PLIST on success, or
:kind and :message on failure, where :kind is `timeout', `transient'
\(retryable) or `invalid-input' (permanent).
Signals an error if the CLI is not installed."
  (unless (executable-find sem-arxiv-executable)
    (error "sem-arxiv binary not found in PATH"))
  (let* ((stdout (generate-new-buffer " *sem-arxiv*"))
         (stderr (generate-new-buffer " *sem-arxiv-stderr*"))
         (done nil)
         (timer nil)
         (proc nil)
         (finish
          (lambda (result)
            (unless done
              (setq done t)
              (when timer (cancel-timer timer))
              (ignore-errors (when (process-live-p proc) (delete-process proc)))
              (dolist (buf (list stdout stderr))
                (when (buffer-live-p buf) (kill-buffer buf)))
              (condition-case cb-err
                  (funcall callback result)
                (error
                 (sem-core-log-error "arxiv" "ARXIV-CAPTURE"
                                     (format "Fetch callback error: %s"
                                             (error-message-string cb-err))
                                     url nil))))))
         (stderr-tail
          (lambda ()
            (if (buffer-live-p stderr)
                (with-current-buffer stderr
                  (car (last (split-string (buffer-string) "\n" t "[ \t]+"))))
              ""))))
    (setq proc
          (make-process
           :name "sem-arxiv"
           :buffer stdout
           :stderr stderr
           :command (list sem-arxiv-executable "fetch" url
                          "--max-chars" (number-to-string (sem-arxiv-max-chars)))
           :connection-type 'pipe
           :noquery t
           :sentinel
           (lambda (process _event)
             (unless (process-live-p process)
               (let ((status (process-status process))
                     (code (process-exit-status process)))
                 (funcall
                  finish
                  (cond
                   ((and (eq status 'exit) (= code 0))
                    (condition-case parse-err
                        (list :paper (sem-arxiv--parse-output
                                      (with-current-buffer stdout
                                        (buffer-substring-no-properties
                                         (point-min) (point-max)))))
                      (error
                       (list :kind 'transient
                             :message (format "unparsable sem-arxiv output: %s"
                                              (error-message-string parse-err))))))
                   ((and (eq status 'exit) (= code 2))
                    (list :kind 'invalid-input :message (funcall stderr-tail)))
                   (t
                    (list :kind 'transient
                          :message (format "sem-arxiv failed (%s %s): %s"
                                           status code (funcall stderr-tail)))))))))))
    (when (and timeout-seconds (> timeout-seconds 0))
      (setq timer
            (run-at-time timeout-seconds nil
                         (lambda ()
                           (funcall finish
                                    (list :kind 'timeout
                                          :message (format "sem-arxiv timed out after %ds"
                                                           timeout-seconds)))))))
    t))

;;; Prompts

(defconst sem-arxiv--math-rules
  (concat
   "\n\n=== MATH RULES (org-mode renders formulas with standard LaTeX only) ===\n"
   "- Inline math: `\\( ... \\)`. Display math: `\\[` and `\\]`, each on its own line. Never use `$...$` or `$$...$$`.\n"
   "- Use only standard LaTeX, amsmath and amssymb commands, e.g. `\\mathbb`, `\\mathcal`, `\\frac`, `\\sum`, `\\le`, `\\log`, `\\operatorname{...}`.\n"
   "- NEVER use a macro defined by the paper (`\\newcommand`, `\\renewcommand`, `\\def`, `\\DeclareMathOperator` at the top of the body). Replace it with its definition: `\\F` defined as `\\mathbb{F}` becomes `\\mathbb{F}`; `\\argmax` becomes `\\operatorname{arg\\,max}`; a macro for a method name becomes the plain-text name.\n"
   "- No `\\label`, `\\ref`, `\\eqref`, `\\cite`, `\\tag` or equation environments; refer to equations and papers in words.\n"
   "- Never put math inside `=code=`, `~verbatim~`, headings or link descriptions.\n"
   "- Keep formulas short: the key definitions and bounds, not derivations. If a formula would need non-standard commands, describe it in words instead.")
  "Formula rules appended to the paper system prompt.")

(defun sem-arxiv--build-system-prompt ()
  "Build the system prompt for paper node generation.
Reads OUTPUT_LANGUAGE at call time (default \"English\")."
  (let ((output-language (or (getenv "OUTPUT_LANGUAGE") "English")))
    (concat
     "You are a specialized Knowledge Management assistant. Your ONLY task is to output valid, raw `org-roam` node text summarizing the provided research paper.\n\n"
     sem-prompts-org-mode-cheat-sheet
     "\n\n=== RULES FOR THIS TASK ===\n"
     "1. NEVER wrap your overall response in markdown code blocks. Output raw org text only.\n"
     "2. At the very top, include a property drawer with the provided ID.\n"
     "3. Below the property drawer, copy the `#+title:`, `#+ROAM_REFS:` and `#+filetags:` lines exactly as given in the expected format.\n"
     "4. Use exactly these sections in this order: `* Summary`, `* Contributions`, `* Method`, `* Results`, `* Limitations`, `* Notes`.\n"
     "5. The first line of the `* Summary` section MUST be: `Source: [[ABS_URL][ABS_URL]]` with the given URL.\n"
     "6. The paper body is LaTeX source (macro definitions first) or text extracted from a PDF. Read the paper's macros using their definitions, but never write them in your output (see MATH RULES). Do not copy long LaTeX fragments.\n"
     "7. In `* Results`, report concrete numbers, datasets and baselines when the paper gives them.\n"
     "8. In `* Limitations`, list limitations stated by the authors and obvious ones they do not state.\n"
     "9. Do NOT write a References or Bibliography section; it is added automatically.\n"
     "10. When Umbrella Nodes are provided, include at least one explicit link to a provided node ID using: `[[id:GIVEN-ID][Title]]`, preferably in `* Notes`."
     sem-arxiv--math-rules
     (format "\n\nOUTPUT LANGUAGE: Write your entire response in %s. Do not use any other language." output-language))))

(defun sem-arxiv--build-user-prompt (paper body umbrella-nodes-alist)
  "Build the user prompt for PAPER (CLI plist) with prepared BODY.
UMBRELLA-NODES-ALIST is an alist of (title . id) for semantic hubs."
  (let ((abs-url (plist-get paper :abs_url))
        (new-id (org-id-new)))
    (concat
     (when umbrella-nodes-alist
       (concat "UMBRELLA NODES MAP:\n"
               (mapconcat (lambda (node)
                            (format "  - %s: [[id:%s][%s]]" (car node) (cdr node) (car node)))
                          umbrella-nodes-alist "\n")
               "\n\nMANDATORY LINK REQUIREMENT: Include at least one explicit `[[id:<umbrella-id>][...]]` link to a provided umbrella node in the generated output.\n\n"))
     "PAPER METADATA:\n"
     "- arXiv id: " (plist-get paper :id) "\n"
     "- Title: " (or (plist-get paper :title) "") "\n"
     "- Authors: " (string-join (plist-get paper :authors) ", ") "\n"
     "- Categories: " (string-join (plist-get paper :categories) ", ") "\n"
     "- Body source: " (or (plist-get paper :source) "latex")
     (if (plist-get paper :truncated) " (truncated to fit the budget)" "") "\n\n"
     "ABSTRACT:\n" (or (plist-get paper :abstract) "") "\n\n"
     "PAPER BODY:\n" body "\n\n"
     "EXPECTED OUTPUT FORMAT:\n"
     ":PROPERTIES:\n"
     ":ID:          " new-id "\n"
     ":END:\n"
     "#+title: " (or (plist-get paper :title) "<Paper Title>") "\n"
     "#+ROAM_REFS: " abs-url "\n"
     "#+filetags: :paper:\n\n"
     "* Summary\n"
     "Source: [[" abs-url "][" abs-url "]]\n"
     "<What problem the paper solves and its main idea, 3-5 sentences>\n\n"
     "* Contributions\n- <Contribution 1>\n- <Contribution 2>\n\n"
     "* Method\n<How it works>\n\n"
     "* Results\n<Key quantitative results>\n\n"
     "* Limitations\n- <Limitation>\n\n"
     "* Notes\n<Connections, links to umbrella nodes if relevant>\n\n"
     "Generate the complete org-roam node following this format.")))

;;; Finalization

(defun sem-arxiv--one-line (text)
  "Return TEXT with all whitespace runs collapsed to single spaces."
  (string-trim (replace-regexp-in-string "[ \t\n\r]+" " " (or text ""))))

(defun sem-arxiv--filetags (paper)
  "Return the `#+filetags:' value for PAPER: paper plus category tags."
  (let ((tags (cons "paper"
                    (delq nil
                          (mapcar (lambda (tag)
                                    (let ((clean (replace-regexp-in-string
                                                  "[^[:alnum:]_@#%]" "" tag)))
                                      (unless (string-empty-p clean) clean)))
                                  (plist-get paper :category_tags))))))
    (concat ":" (string-join (delete-dups tags) ":") ":")))

(defun sem-arxiv--set-keyword (key value)
  "Set the `#+KEY:' line in the current buffer to VALUE.
Inserts the line after `#+title:' (or the first drawer) when absent."
  (goto-char (point-min))
  (let ((case-fold-search t)
        (line (format "#+%s: %s" key value)))
    (if (re-search-forward (concat "^#\\+" (regexp-quote key) ":.*$") nil t)
        (replace-match line t t)
      (goto-char (point-min))
      (cond
       ((re-search-forward "^#\\+title:.*$" nil t) (end-of-line))
       ((re-search-forward "^:END:[ \t]*$" nil t) (end-of-line))
       (t (goto-char (point-min)) (insert line "\n") (setq line nil)))
      (when line (insert "\n" line)))))

(defun sem-arxiv--add-properties (pairs)
  "Add (NAME . VALUE) PAIRS to the first property drawer; skip empty values."
  (goto-char (point-min))
  (when (and (re-search-forward "^:PROPERTIES:[ \t]*$" nil t)
             (re-search-forward "^:END:[ \t]*$" nil t))
    (beginning-of-line)
    (dolist (pair pairs)
      (let ((value (sem-arxiv--one-line (cdr pair))))
        (unless (string-empty-p value)
          (insert (format ":%s: %s\n" (car pair) value)))))))

(defun sem-arxiv--references-section (bibliography)
  "Return the `* References' section holding raw BIBLIOGRAPHY."
  (let ((escaped (org-escape-code-in-string bibliography)))
    (concat "* References\n"
            ":PROPERTIES:\n"
            ":REFS:     raw\n"
            ":END:\n"
            "#+begin_export latex\n"
            escaped
            (unless (string-suffix-p "\n" escaped) "\n")
            "#+end_export\n")))

(defun sem-arxiv--finalize (text paper)
  "Return node TEXT with the deterministic fields of PAPER applied."
  (let ((abs-url (plist-get paper :abs_url)))
    (with-temp-buffer
      (insert text)
      (sem-arxiv--set-keyword "title" (sem-arxiv--one-line (plist-get paper :title)))
      (sem-arxiv--set-keyword "ROAM_REFS" abs-url)
      (sem-arxiv--set-keyword "filetags" (sem-arxiv--filetags paper))
      (goto-char (point-min))
      (when (re-search-forward "^Source: \\[\\[[^]]*\\]\\[[^]]*\\]\\]" nil t)
        (replace-match (format "Source: [[%s][%s]]" abs-url abs-url) t t))
      (sem-arxiv--add-properties
       (list (cons "ARXIV_ID" (plist-get paper :id))
             (cons "ARXIV_PRIMARY" (plist-get paper :primary_category))
             (cons "AUTHORS" (string-join (plist-get paper :authors) "; "))
             (cons "DOI" (plist-get paper :doi))))
      (goto-char (point-max))
      (skip-chars-backward " \t\n")
      (delete-region (point) (point-max))
      (insert "\n")
      (let ((bibliography (plist-get paper :bibliography)))
        (when (and bibliography (not (string-empty-p (string-trim bibliography))))
          (insert "\n" (sem-arxiv--references-section bibliography))))
      (buffer-string))))

;;; Pipeline

(defun sem-arxiv--process-fetched (url callback deadline result)
  "Continue the capture of URL after the CLI finished with RESULT.
CALLBACK and DEADLINE are as in `sem-arxiv-process'.
Returns t when the LLM request was started, nil otherwise."
  (cl-block sem-arxiv--process-fetched
    (condition-case err
        (let ((paper (plist-get result :paper))
              (kind (plist-get result :kind))
              (message-text (or (plist-get result :message) "")))
          (cond
           ((eq kind 'timeout)
            (sem-url-capture--log-timeout-fail url "fetch")
            (when callback (funcall callback nil (list :url url :failure-kind 'timeout)))
            nil)
           ((eq kind 'invalid-input)
            (sem-core-log-error "arxiv" "ARXIV-CAPTURE"
                                (format "Unusable arXiv reference: %s" message-text)
                                url nil)
            (when callback (funcall callback nil (list :url url :failure-kind 'invalid-input)))
            nil)
           ((null paper)
            (sem-core-log-error "arxiv" "ARXIV-CAPTURE" message-text url nil)
            (when callback (funcall callback nil (list :url url)))
            nil)
           (t
            (let* ((abs-url (plist-get paper :abs_url))
                   (body (replace-regexp-in-string "[ \t]+" " " (or (plist-get paper :body) "")))
                   (security-result nil))
              (condition-case sanitize-err
                  (setq security-result (sem-security-sanitize-for-llm body))
                (error
                 (sem-core-log "arxiv" "ARXIV-CAPTURE" "DLQ"
                               (format "Security preflight failed, moved to DLQ: %s" url)
                               nil)
                 (sem-core-log-error "security" "ARXIV-CAPTURE"
                                     (error-message-string sanitize-err)
                                     (format "[content withheld: %d chars] %s" (length body) url)
                                     nil
                                     (list :priority "[#A]" :tags '("security")))
                 (when callback
                   (funcall callback nil (list :url url :failure-kind 'security-malformed)))
                 (cl-return-from sem-arxiv--process-fetched nil)))
              (sem-core-log "arxiv" "ARXIV-CAPTURE" "OK"
                            (format "Fetched %s (%s, %d chars%s)" abs-url
                                    (plist-get paper :source) (length body)
                                    (if (plist-get paper :truncated) ", truncated" ""))
                            nil)
              (sem-url-capture--request-node
               abs-url callback deadline
               (sem-arxiv--build-system-prompt)
               (sem-arxiv--build-user-prompt paper (car security-result)
                                             (sem-url-capture--get-umbrella-nodes))
               (cadr security-result)
               (lambda (text) (sem-arxiv--finalize text paper)))))))
      (error
       (sem-core-log-error "arxiv" "ARXIV-CAPTURE" (error-message-string err) url nil)
       (when callback (funcall callback nil (list :url url)))
       nil))))

(defun sem-arxiv-process (url &optional callback)
  "Capture the arXiv paper at URL as an org-roam `:paper:' node.

CALLBACK is an optional function of (FILEPATH CONTEXT) called once when
complete, with the same contract as for `sem-url-capture-process':
FILEPATH is the saved node on success, nil on failure; CONTEXT carries
:failure-kind `timeout', `rate-limited', `security-malformed' or
`invalid-input' when known.  The 5-minute budget starts when the queued
CLI process starts.  Returns t when the capture was queued, nil otherwise."
  (condition-case err
      (progn
        (unless (executable-find sem-arxiv-executable)
          (error "sem-arxiv binary not found in PATH"))
        (sem-core-log "arxiv" "ARXIV-CAPTURE" "OK" (format "Queued: %s" url) nil)
        (sem-arxiv--enqueue
         (lambda (done)
           (let ((deadline (time-add (current-time)
                                     (seconds-to-time sem-url-capture-timeout-seconds))))
             (condition-case job-err
                 (sem-arxiv--fetch-async
                  url (sem-url-capture--remaining-seconds deadline)
                  (lambda (result)
                    (funcall done)
                    (sem-arxiv--process-fetched url callback deadline result)))
               (error
                (funcall done)
                (sem-core-log-error "arxiv" "ARXIV-CAPTURE"
                                    (error-message-string job-err) url nil)
                (when callback (funcall callback nil (list :url url))))))))
        t)
    (error
     (sem-core-log-error "arxiv" "ARXIV-CAPTURE" (error-message-string err) url nil)
     (when callback (funcall callback nil (list :url url)))
     nil)))

(provide 'sem-arxiv)
;;; sem-arxiv.el ends here
