;;; emagent-test-helpers.el --- Shared helpers for emagent tests -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; A fake transport that records what the client writes, and helpers
;; to run the fake agent over real pipes.

;;; Code:

(require 'cl-lib)
(require 'emagent-acp-rpc)

(defvar emagent-test-dir
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory of the test files.")

(defun emagent-test-python ()
  "Return the Python 3 executable for the fake agent."
  (or (getenv "EMAGENT_PYTHON") "python3"))

(cl-defstruct (emagent-test-wire (:constructor emagent-test-wire--make))
  "Records the lines that a fake transport sent."
  (lines nil))

(defun emagent-test-wire-messages (wire)
  "Return the messages that were sent on WIRE, oldest first, parsed."
  (mapcar (lambda (line) (emagent-acp-json-parse (string-trim-right line)))
          (reverse (emagent-test-wire-lines wire))))

(defun emagent-test-wire-last (wire)
  "Return the last message sent on WIRE, parsed."
  (car (last (emagent-test-wire-messages wire))))

(cl-defun emagent-test-rpc (&rest args)
  "Return (RPC . WIRE): an RPC on a fake transport.
ARGS are passed to `emagent-acp-rpc-make'."
  (let* ((wire (emagent-test-wire--make))
         (rpc (apply #'emagent-acp-rpc-make
                     :send-function (lambda (line)
                                      (push line (emagent-test-wire-lines wire)))
                     args)))
    (cons rpc wire)))

(defun emagent-test-feed (rpc &rest messages)
  "Feed MESSAGES (plists or strings) to RPC as received text, then drain."
  (dolist (message messages)
    (emagent-acp-rpc-receive
     rpc (if (stringp message)
             message
           (concat (emagent-acp-json-serialize message) "\n"))))
  (emagent-acp-rpc-drain-now rpc))

(defun emagent-test-scenario (name)
  "Return the absolute path of the scenario file NAME."
  (expand-file-name (concat "scenarios/" name ".jsonl") emagent-test-dir))

(defun emagent-test-fake-agent-command (scenario)
  "Return the command that runs the fake agent with SCENARIO."
  (list (emagent-test-python)
        (expand-file-name "fake-agent.py" emagent-test-dir)
        (emagent-test-scenario scenario)))

(defun emagent-test-wait (predicate &optional timeout)
  "Run timers and process output until PREDICATE is non-nil.
Give up after TIMEOUT seconds (default 10).  Return the value of
PREDICATE."
  (let ((deadline (+ (float-time) (or timeout 10)))
        value)
    (while (and (not (setq value (funcall predicate)))
                (< (float-time) deadline))
      (accept-process-output nil 0.02))
    value))

(provide 'emagent-test-helpers)

;;; emagent-test-helpers.el ends here
