;;; emagent-org.el --- Streaming Markdown to Org conversion -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Kailash Sethuraman

;; Author: Kailash Sethuraman
;; Keywords: tools, outlines

;; This file is part of emagent.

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

;; ACP message text is Markdown.  The chat buffer is Org.  This file
;; converts Markdown to Org one complete line at a time, so the chat
;; never rewrites text that is already in the buffer.
;;
;; A converter is a small state: whether we are inside a code fence,
;; the fence marker, and the heading depth of the turn.  Feed it lines
;; with `emagent-org-convert-line'; it returns the Org text for the
;; line.  The state is independent of the agent (docs/CONFORMANCE.md).
;;
;; Converted:
;;   ```lang ... ```       -> #+begin_src lang ... #+end_src
;;   ~~~ ... ~~~           -> the same
;;   # Heading             -> a heading below the turn level
;;   lines that Org would read as structure (#+, :PROPERTIES:, * at
;;   column 0 that are not Markdown headings) are escaped with a comma,
;;   like Org itself does inside blocks.
;;   **bold**, `code`, [text](url) inline markup -> *bold*, ~code~,
;;   [[url][text]].
;; Inside a source block, lines are escaped the Org way: a line that
;; starts with "*" or "#+" gets a leading comma.

;;; Code:

(require 'cl-lib)
(require 'subr-x)

(cl-defstruct (emagent-org-converter
               (:constructor emagent-org-converter-make)
               (:copier nil))
  "The state of a streaming Markdown to Org conversion."
  (level 2 :documentation "Org level of a Markdown level-1 heading.")
  (fence nil :documentation "The open fence string, or nil.")
  (fence-indent 0 :documentation "Indent of the open fence."))

(defconst emagent-org--fence-regexp
  "\\`\\([ \t]*\\)\\(`\\{3,\\}\\|~\\{3,\\}\\)[ \t]*\\([^`[:space:]]*\\)[^`]*\\'"
  "Regexp for a Markdown fence line: indent, fence, language.")

(defun emagent-org-escape-block-line (line)
  "Return LINE escaped for the inside of an Org block."
  (if (string-match-p "\\`[ \t]*\\(\\*\\|#\\+\\|,\\*\\|,#\\+\\)" line)
      (concat "," line)
    line))

(defun emagent-org--inline (line)
  "Convert the Markdown inline markup of LINE to Org.
Code spans are converted first and protected, so their contents
are not touched by the other rules."
  (let ((pieces nil) (start 0))
    ;; Split on code spans: `x` -> ~x~.
    (while (string-match "`\\([^`\n]+\\)`" line start)
      (push (emagent-org--inline-text (substring line start (match-beginning 0))) pieces)
      (let ((code (match-string 1 line)))
        (push (if (string-search "~" code) (concat "=" code "=") (concat "~" code "~"))
              pieces))
      (setq start (match-end 0)))
    (push (emagent-org--inline-text (substring line start)) pieces)
    (apply #'concat (nreverse pieces))))

(defun emagent-org--inline-text (text)
  "Convert bold and links in TEXT, which has no code spans."
  (when (string-search "**" text)
    (setq text (replace-regexp-in-string
                "\\*\\*\\([^*\n]+?\\)\\*\\*" "*\\1*" text t)))
  (when (string-search "](" text)
    (setq text (replace-regexp-in-string
                "\\[\\([^]\n]+\\)\\](\\([^) \n]+\\))" "[[\\2][\\1]]" text t)))
  text)

(defun emagent-org-convert-line (converter line)
  "Convert one complete Markdown LINE (without newline) with CONVERTER.
Return the Org text for LINE, without a newline."
  (let ((fence (emagent-org-converter-fence converter)))
    (cond
     ;; Inside a fence: a matching close ends it.
     (fence
      (if (and (string-match emagent-org--fence-regexp line)
               (string-prefix-p fence (match-string 2 line))
               (string-empty-p (match-string 3 line)))
          (emagent-org-converter-close converter)
        (emagent-org-escape-block-line line)))
     ;; A fence opens a source block.
     ((string-match emagent-org--fence-regexp line)
      (let ((indent (length (match-string 1 line)))
            (lang (match-string 3 line)))
        (setf (emagent-org-converter-fence converter) (match-string 2 line)
              (emagent-org-converter-fence-indent converter) indent)
        (concat (make-string indent ?\s) "#+begin_src"
                (if (string-empty-p lang) "" (concat " " lang)))))
     ;; A Markdown heading becomes an Org heading below the turn.
     ((string-match "\\`\\(#\\{1,6\\}\\)[ \t]+\\(.*?\\)[ \t#]*\\'" line)
      (concat (make-string (+ (emagent-org-converter-level converter)
                              (1- (length (match-string 1 line))))
                           ?*)
              " " (emagent-org--inline (match-string 2 line))))
     ;; Lines that Org would read as structure are escaped.
     ;; Org also reads indented keywords and drawers, so allow indentation.
     ((string-match-p "\\`\\(\\*+ \\|[ \t]*#\\+\\|[ \t]*:[A-Za-z_]+:[ \t]*\\'\\)" line)
      (concat "," (emagent-org--inline line)))
     ;; A Markdown list item "* x" at column 0 is a heading in Org.
     ;; It was handled above; indented ones are fine.
     (t (emagent-org--inline line)))))

(defun emagent-org-convert-string (converter text)
  "Convert the complete lines of the Markdown TEXT with CONVERTER.
TEXT must end at a line boundary, or its last line is converted as
if it were complete.  Return the Org text."
  (mapconcat (lambda (line) (emagent-org-convert-line converter line))
             (split-string text "\n") "\n"))

(defun emagent-org-converter-close (converter)
  "Return the text that closes an open block of CONVERTER, or nil.
Call it when a message ends inside a fence."
  (when (emagent-org-converter-fence converter)
    (setf (emagent-org-converter-fence converter) nil)
    (concat (make-string (emagent-org-converter-fence-indent converter) ?\s)
            "#+end_src")))

(defun emagent-org-convert (text &optional level)
  "Convert the whole Markdown TEXT to Org, with headings at LEVEL.
A convenience for one-shot conversion, for example of a transcript."
  (let* ((converter (emagent-org-converter-make :level (or level 2)))
         (body (emagent-org-convert-string converter (string-trim-right text "\n+")))
         (close (emagent-org-converter-close converter)))
    (if close (concat body "\n" close) body)))

(provide 'emagent-org)

;;; emagent-org.el ends here
