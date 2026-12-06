;;; emagent-org-test.el --- Tests for emagent-org -*- lexical-binding: t; -*-

;;; Commentary:

;; Tests for the streaming Markdown to Org converter.

;;; Code:

(require 'ert)
(require 'emagent-org)

(ert-deftest emagent-org-fences ()
  "Fences become source blocks; the inside is escaped, not converted."
  (should (equal (emagent-org-convert "Text:\n```elisp\n(message \"**x**\")\n* not heading\n#+TITLE\n```\nafter")
                 "Text:\n#+begin_src elisp\n(message \"**x**\")\n,* not heading\n,#+TITLE\n#+end_src\nafter"))
  (should (equal (emagent-org-convert "~~~\nplain\n~~~")
                 "#+begin_src\nplain\n#+end_src"))
  (should (equal (emagent-org-convert "````md\n```\ninner\n```\n````")
                 "#+begin_src md\n```\ninner\n```\n#+end_src")))

(ert-deftest emagent-org-unclosed-fence ()
  "A message that ends inside a fence is closed."
  (should (equal (emagent-org-convert "```py\nx = 1") "#+begin_src py\nx = 1\n#+end_src")))

(ert-deftest emagent-org-headings-are-demoted ()
  "Markdown headings go below the turn level."
  (should (equal (emagent-org-convert "# Top\n## Sub ##\n###### Deep" 3)
                 "*** Top\n**** Sub\n******** Deep"))
  (should (equal (emagent-org-convert "#hashtag") "#hashtag")))

(ert-deftest emagent-org-structure-is-escaped ()
  "Lines that would be Org structure are escaped."
  (should (equal (emagent-org-convert "* item\n#+begin_src\n:PROPERTIES:\n  * indented")
                 ",* item\n,#+begin_src\n,:PROPERTIES:\n  * indented"))
  ;; Org reads indented keywords and drawers too.
  (should (equal (emagent-org-convert "  #+SETUPFILE: /tmp/x.org\n #+STARTUP: showall\n  :PROPERTIES:")
                 ",  #+SETUPFILE: /tmp/x.org\n, #+STARTUP: showall\n,  :PROPERTIES:"))
  (with-temp-buffer
    (insert (emagent-org-convert "  #+STARTUP: showeverything\n\t#+TITLE: x"))
    (let ((org-inhibit-startup t)) (org-mode))
    (should-not (org-collect-keywords '("STARTUP" "TITLE")))))

(ert-deftest emagent-org-inline ()
  "Bold, code and links convert; code contents stay literal."
  (should (equal (emagent-org-convert "Use **bold** and `a **b**` and [docs](https://x.y/z).")
                 "Use *bold* and ~a **b**~ and [[https://x.y/z][docs]]."))
  (should (equal (emagent-org-convert "`a~b`") "=a~b=")))

(ert-deftest emagent-org-streaming-equals-whole ()
  "Line-by-line conversion equals whole-text conversion."
  (let* ((text "# H\nsome `code`\n```sh\nls\n```\n- a **b**\n")
         (converter (emagent-org-converter-make :level 2))
         (lines (butlast (split-string text "\n"))))
    (should (equal (mapconcat (lambda (l) (emagent-org-convert-line converter l)) lines "\n")
                   (emagent-org-convert text)))))

(provide 'emagent-org-test)

;;; emagent-org-test.el ends here
