;;; emagent-review.el --- Review, side panes and export for emagent -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Review the work of an agent with the buffers Emacs already has:
;;
;; - `emagent-diff-review' (C-c C-d): the Git diff of the working tree
;;   in `diff-mode'.  The diff is made with a temporary index, so the
;;   real index does not change.
;; - `emagent-diff-mode': a minor mode for any `diff-mode' buffer, also
;;   `vc-diff' and patch files.  C-c C-c sends the diff, with the
;;   comments that you wrote into it, to a chat; C-c C-h sends the hunk
;;   at point.
;; - `emagent-transcript-review' (C-c C-v): the latest turn as Org, to
;;   annotate and send back as feedback (C-c C-c).
;; - `emagent-show-side-panes' (C-c C-w): the diff, the latest turn and
;;   `vc-dir' next to the chat, each shown with `display-buffer'.
;;   After a turn the panes update in the background; they appear only
;;   when you ask.
;; - `emagent-export-org' (C-c C-e): the whole conversation as Org.
;;
;; The transcript and the export read the session model, not the chat
;; buffer.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'diff-mode)
(require 'org)
(declare-function vc-dir "vc-dir")
(require 'emagent)
(require 'emagent-org)

(defcustom emagent-side-panes-display-alist
  '((diff (side . bottom) (slot . 0) (window-height . 0.35))
    (transcript (side . right) (slot . 0) (window-width . 0.33))
    (vc (side . right) (slot . 1) (window-width . 0.33)))
  "Where `emagent-show-side-panes' shows each pane.
Each entry is (PANE . ALIST); PANE is `diff', `transcript' or `vc'.
ALIST goes to `display-buffer-in-side-window'.  A rule for the pane
buffers in `display-buffer-alist' takes precedence."
  :type '(alist :key-type symbol :value-type sexp)
  :group 'emagent)

(defcustom emagent-side-panes '(diff transcript vc)
  "The panes that `emagent-show-side-panes' shows.
A list of `diff' (the Git diff), `transcript' (the latest turn) and
`vc' (`vc-dir').  The diff and the transcript also update after each
turn when they are in the list."
  :type '(set (const :tag "Git diff" diff)
              (const :tag "Transcript of the latest turn" transcript)
              (const :tag "vc-dir" vc))
  :group 'emagent)

(defvar-local emagent-review--view nil
  "The chat view that this review buffer belongs to, or nil.")

(defun emagent-review--target (&optional choose)
  "Return the chat view for the prompt of this buffer.
That is the chat of the review buffer, else a chat that the user
chooses.  With CHOOSE non-nil, choose a chat even when this
buffer belongs to one."
  (let ((view (and (not choose) emagent-review--view)))
    (if (and view (buffer-live-p (emagent--view-buffer view)))
        view
      (let ((emagent--buffer-view nil))
        (emagent-read-view "Send to chat: ")))))

(defun emagent-review--send (text &optional choose)
  "Send TEXT to the chat of this buffer and show the chat.
With CHOOSE non-nil, choose the destination chat."
  (when (string-blank-p text)
    (user-error "Nothing to send"))
  (let ((view (emagent-review--target choose)))
    (emagent-send-text view (string-trim text))
    (pop-to-buffer (emagent--view-buffer view))))

(defun emagent-review--buffer (name mode view text)
  "Return the buffer NAME in MODE for VIEW, filled with TEXT.
An existing buffer with unsent edits is kept as it is."
  (let ((buffer (get-buffer-create name)))
    (with-current-buffer buffer
      (unless (and (buffer-modified-p) (eq major-mode mode))
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert text))
        (unless (eq major-mode mode) (funcall mode))
        (setq emagent-review--view view)
        (set-buffer-modified-p nil)
        (goto-char (point-min))))
    buffer))

(defun emagent-review--name (kind view)
  "Return the buffer name of the KIND pane of VIEW."
  (format "*emagent-%s: %s*" kind
          (string-trim (buffer-name (emagent--view-buffer view)) "\\*" "\\*")))

;;;; Git diff with a temporary index

(defun emagent-review--git (&rest args)
  "Run git with ARGS in `default-directory'; return its output or nil."
  (with-temp-buffer
    (when (eql 0 (apply #'process-file "git" nil (list t nil) nil args))
      (buffer-string))))

(defun emagent-git-diff (directory)
  "Return the Git diff of the working tree of DIRECTORY, or nil.
Untracked files that Git does not ignore are included as new files.
The diff is made with a copy of the index, so the real index of the
repository does not change.  Return nil outside a Git working tree."
  (let* ((default-directory (file-name-as-directory directory))
         (root (emagent-review--git "rev-parse" "--show-toplevel")))
    (when root
      (let* ((default-directory (file-name-as-directory (string-trim root)))
             (git-dir (expand-file-name (string-trim (emagent-review--git "rev-parse" "--git-dir"))))
             (index (expand-file-name "index" git-dir))
             (temp (make-temp-file "emagent-index-"))
             (process-environment (cons (concat "GIT_INDEX_FILE=" temp) process-environment)))
        (unwind-protect
            (progn
              (if (file-exists-p index)
                  ;; Keep the time: Git compares it with file times to
                  ;; catch a change made in the same second as the commit.
                  (copy-file index temp t t)
                ;; Git rejects an empty index file; let it make one.
                (delete-file temp))
              (when (emagent-review--git "add" "-u" ".")
                (let ((tracked (or (emagent-review--git "diff" "--cached" "--no-ext-diff"
                                                        "--no-color")
                                   "")))
                  (emagent-review--git "add" "-N" ".")
                  (let ((untracked (or (emagent-review--git "diff" "--no-ext-diff" "--no-color")
                                       "")))
                    (string-trim-right (concat tracked untracked))))))
          (ignore-errors (delete-file temp)))))))

;;;; Diff review

(defvar-keymap emagent-diff-mode-map
  :doc "Keymap of `emagent-diff-mode'."
  "C-c C-c" #'emagent-diff-send
  "C-c C-h" #'emagent-diff-send-hunk)

;;;###autoload
(define-minor-mode emagent-diff-mode
  "Send a diff, or one hunk of it, with your comments to an emagent chat.
Use it in any `diff-mode' buffer: write comments into the diff,
then send the buffer with \\[emagent-diff-send], or the hunk at
point with \\[emagent-diff-send-hunk].

\\{emagent-diff-mode-map}"
  :lighter " emagent")

(defconst emagent-review--diff-preamble
  "# Goal\nAddress the review comments in the diff below.\n\n# Instructions\nI wrote comments directly into the diff.  Treat them as requested changes, and change the working tree to match.\n\n# Diff with comments\n\n"
  "The text before the diff in a diff prompt.")

(defun emagent-diff-send (&optional choose)
  "Send this diff, with the comments in it, to a chat.
With a prefix argument (CHOOSE), ask which chat to send it to."
  (interactive "P")
  (emagent-review--send
   (concat emagent-review--diff-preamble
           (emagent--fence (buffer-substring-no-properties (point-min) (point-max))))
   choose))

(defun emagent-review--diff-buffer (view)
  "Update the diff buffer of VIEW and return it, or nil without a diff."
  (let ((diff (emagent-git-diff (emagent--view-directory view))))
    (when (and diff (not (string-empty-p diff)))
      (let ((buffer (emagent-review--buffer (emagent-review--name "diff" view)
                                            #'diff-mode view (concat diff "\n"))))
        (with-current-buffer buffer
          (setq buffer-read-only nil)
          (setq-local diff-default-read-only nil)
          (setq default-directory (file-name-as-directory (emagent--view-directory view)))
          (emagent-diff-mode 1))
        buffer))))

;;;###autoload
(defun emagent-diff-review (&optional view)
  "Show the Git diff of the directory of VIEW (default: this chat, or ask).
The buffer is in `diff-mode' with `emagent-diff-mode'."
  (interactive)
  (let ((view (or view (emagent-read-view))))
    (pop-to-buffer (or (emagent-review--diff-buffer view)
                       (user-error "No Git diff to review")))))

(defun emagent-review--hunk-at-point ()
  "Return the diff hunk at point, with its file header, or nil."
  (save-excursion
    (ignore-errors
      (let* ((start (progn (diff-beginning-of-hunk) (point)))
             (end (progn (diff-end-of-hunk) (point)))
             (header (save-excursion
                       (goto-char start)
                       (diff-beginning-of-file)
                       (buffer-substring-no-properties (point) (progn (diff-hunk-next) (point))))))
        (concat header (buffer-substring-no-properties start end))))))

(defun emagent-diff-send-hunk (&optional choose)
  "Send the diff hunk at point, with its comments, to a chat.
With a prefix argument (CHOOSE), ask which chat to send it to."
  (interactive "P")
  (let ((hunk (or (emagent-review--hunk-at-point) (user-error "No diff hunk at point"))))
    (emagent-review--send (concat "# Goal\nAddress the comments in this hunk, or improve the change.\n\n# Hunk\n"
                                  (emagent--fence hunk))
                          choose)))

;;;; Transcript

(defun emagent-review--messages (session &optional latest-only)
  "Return the user and agent messages of SESSION as (ROLE . TEXT), oldest first.
With LATEST-ONLY, start at the last user message, if any.
Thoughts and tool calls are left out."
  (let* ((entries (emagent-acp-session-transcript session))
         (start entries))
    (when latest-only
      ;; Find the turn before joining the text chunks of its messages.
      (cl-loop for tail on entries
               for entry = (car tail)
               when (and (emagent-acp-message-p entry)
                         (eq (emagent-acp-message-role entry) 'user))
               do (setq start tail)))
    (cl-loop for entry in start
             when (and (emagent-acp-message-p entry)
                       (memq (emagent-acp-message-role entry) '(user agent)))
             collect (cons (emagent-acp-message-role entry)
                           (emagent-acp-message-text entry)))))

(defun emagent-review--org (messages level)
  "Return MESSAGES as Org with role headings at LEVEL.
Consecutive agent messages share one heading."
  (let ((parts nil) (previous nil))
    (dolist (message messages)
      (unless (eq (car message) previous)
        (push (format "%s %s\n" (make-string level ?*)
                      (if (eq (car message) 'user) "You" "Assistant"))
              parts))
      (setq previous (car message))
      (let ((text (string-trim (cdr message))))
        (unless (string-empty-p text)
          (push (concat (emagent-org-convert text (1+ level)) "\n") parts))))
    (apply #'concat (nreverse parts))))

(defun emagent-transcript-send (&optional choose)
  "Send this transcript, with your feedback in it, to its chat.
With a prefix argument (CHOOSE), ask which chat to send it to."
  (interactive "P")
  (emagent-send-buffer (unless choose (emagent-review--target))))

(defvar-keymap emagent-transcript-review-mode-map
  :doc "Keymap of `emagent-transcript-review-mode'."
  "C-c C-c" #'emagent-transcript-send)

(define-derived-mode emagent-transcript-review-mode org-mode "emagent-transcript"
  "Major mode to give feedback on the latest turn of an emagent chat.
Write feedback into the transcript, then send it with
\\[emagent-transcript-send].

\\{emagent-transcript-review-mode-map}")

(defconst emagent-review--transcript-preamble
  "Feedback on your last reply.  My comments are inline in the transcript below.\n\n"
  "The text before the transcript in a transcript review buffer.")

(defun emagent-review--transcript-buffer (view)
  "Return the transcript review buffer of VIEW, or nil without messages."
  (when-let* ((session (emagent--view-session view))
              (messages (emagent-review--messages session t)))
    (emagent-review--buffer (emagent-review--name "transcript" view)
                            #'emagent-transcript-review-mode view
                            (concat emagent-review--transcript-preamble
                                    (emagent-review--org messages 1)))))

;;;###autoload
(defun emagent-transcript-review (&optional view)
  "Review the latest turn of VIEW (default: this chat, or ask) as Org."
  (interactive)
  (let ((view (or view (emagent-read-view))))
    (pop-to-buffer (or (emagent-review--transcript-buffer view)
                       (user-error "No messages yet")))))

;;;###autoload
(defun emagent-export-org (&optional view)
  "Show the whole conversation of VIEW (default: this chat, or ask) as Org."
  (interactive)
  (let* ((view (or view (emagent-read-view)))
         (session (emagent--session view))
         (messages (or (emagent-review--messages session) (user-error "No messages yet")))
         (buffer (generate-new-buffer (emagent-review--name "export" view))))
    (with-current-buffer buffer
      (insert (format "#+TITLE: %s\n#+DATE: %s\n#+PROPERTY: session %s\n\n* Conversation\n"
                      (or (emagent-acp-session-title session)
                          (format "emagent: %s" (emagent-acp-connection-name
                                                 (emagent--view-connection view))))
                      (format-time-string "%Y-%m-%d %H:%M")
                      (emagent-acp-session-id session))
              (emagent-review--org messages 2))
      (org-mode)
      (goto-char (point-min)))
    (pop-to-buffer buffer)))

;;;; Side panes

(defun emagent-review--vc-buffer (view)
  "Return a `vc-dir' buffer for the Git root of VIEW, or nil."
  (let ((default-directory (file-name-as-directory (emagent--view-directory view))))
    (when-let* ((root (emagent-review--git "rev-parse" "--show-toplevel")))
      (require 'vc-dir)
      (save-window-excursion
        (vc-dir (string-trim root) 'Git)
        (current-buffer)))))

;;;###autoload
(defun emagent-show-side-panes (&optional view)
  "Show the side panes of VIEW (default: this chat, or ask).
The panes are the Git diff, the latest turn and `vc-dir'.  Each is
shown with `display-buffer', in the side window that
`emagent-side-panes-display-alist' names, unless a rule in
`display-buffer-alist' places it."
  (interactive)
  (let ((view (or view (emagent-read-view))))
    (dolist (pane (emagent-review--panes view))
      (display-buffer (cdr pane)
                      (cons '(display-buffer-reuse-window display-buffer-in-side-window)
                            (alist-get (car pane) emagent-side-panes-display-alist))))))

(defconst emagent-review--pane-builders
  '((diff . emagent-review--diff-buffer)
    (transcript . emagent-review--transcript-buffer)
    (vc . emagent-review--vc-buffer))
  "The function that builds the buffer of each pane, by pane name.")

(defun emagent-review--panes (view)
  "Update the pane buffers of VIEW; return them as (PANE . BUFFER)."
  (let (panes)
    (pcase-dolist (`(,pane . ,builder) emagent-review--pane-builders)
      (when (memq pane emagent-side-panes)
        (when-let* ((buffer (funcall builder view)))
          (push (cons pane buffer) panes))))
    (nreverse panes)))

;;;###autoload
(defun emagent-review-after-turn (view _reason)
  "Update the pane buffers of VIEW after a turn, without showing them.
Panes that are already in a window show the new state.  This is
the default of `emagent-turn-end-functions'."
  (when (memq 'diff emagent-side-panes) (emagent-review--diff-buffer view))
  (when (memq 'transcript emagent-side-panes)
    (emagent-review--transcript-buffer view)))

(provide 'emagent-review)

;;; emagent-review.el ends here
