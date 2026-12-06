;;; emagent-fixture-test.el --- Replay recorded live traffic offline -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Every file in docs/probes/live/ is the redacted traffic of one live
;; test (`make live RECORD=docs/probes/live').  These tests replay the
;; agent side of each file through the real client and a chat buffer:
;;
;; - The log is walked in its recorded order.  A recorded client
;;   request makes the client do the same action (new, load, resume,
;;   prompt, cancel, set config option), so it sends the request
;;   itself.  A recorded response goes back with the id that the client
;;   used for the oldest open request of the same method.
;; - Notifications and agent requests are fed where they were.  The
;;   client answers agent requests as usual (the policy is allow); the
;;   answer is not checked against the recording.
;;
;; The checks are agent-independent: no fault is counted, every
;; session/update reduces, the transcript has agent text, the chat
;; buffer is well-formed Org, and the client never sends `_meta' or
;; calls a method that the agent did not advertise.

;;; Code:

(require 'ert)
(require 'emagent-test-helpers)
(require 'emagent-chat-test-helpers)
(require 'emagent-acp-traffic)
(require 'emagent)

(defun emagent-fixture--files ()
  "Return the live fixture files, without the results files."
  (seq-remove (lambda (f) (string-suffix-p "-results.jsonl" f))
              (directory-files (expand-file-name "../docs/probes/live" emagent-test-dir)
                               t "\\.jsonl\\'")))

(defun emagent-fixture--tree-has-meta-p (value)
  "Return non-nil when VALUE contains the key `:_meta' anywhere."
  (cond ((vectorp value) (seq-some #'emagent-fixture--tree-has-meta-p value))
        ((and (consp value) (keywordp (car value)))
         (or (plist-member value :_meta)
             (cl-loop for (_k v) on value by #'cddr
                      thereis (emagent-fixture--tree-has-meta-p v))))
        (t nil)))

(cl-defstruct (emagent-fixture (:constructor emagent-fixture--make) (:copier nil))
  "The state of one replay."
  connection wire rpc
  (views nil :documentation "Chat views, newest first.")
  (requests (make-hash-table :test #'equal)
            :documentation "Recorded id -> (METHOD N SESSION-ID), the Nth request of METHOD.")
  (counts (make-hash-table :test #'equal) :documentation "Method -> recorded requests."))

(defun emagent-fixture--note-request (fixture message)
  "Remember the recorded client request MESSAGE of FIXTURE by its order."
  (let* ((method (plist-get message :method))
         (n (gethash method (emagent-fixture-counts fixture) 0)))
    (puthash method (1+ n) (emagent-fixture-counts fixture))
    (puthash (plist-get message :id)
             (list method n (plist-get (plist-get message :params) :sessionId))
             (emagent-fixture-requests fixture))))

(defun emagent-fixture--client-id (fixture recorded-id)
  "Return the id of the client request of FIXTURE that RECORDED-ID was.
The replay sends the requests of each method in the recorded order,
so the Nth recorded request of a method is the Nth one on the wire.
Responses that arrive out of order thus reach the right request.
Signal an error when that request is for another session."
  (when-let* ((key (gethash recorded-id (emagent-fixture-requests fixture)))
              (sent (seq-filter (lambda (m) (and (equal (plist-get m :method) (car key))
                                                 (plist-member m :id)))
                                (emagent-test-wire-messages (emagent-fixture-wire fixture))))
              (message (nth (nth 1 key) sent)))
    (unless (equal (plist-get (plist-get message :params) :sessionId) (nth 2 key))
      (error "Response %s matched a request for another session" recorded-id))
    (plist-get message :id)))

(defun emagent-fixture--view-of (fixture session-id)
  "Return the view of FIXTURE that shows SESSION-ID, or nil."
  (seq-find (lambda (v) (and (emagent--view-session v)
                             (equal (emagent-acp-session-id (emagent--view-session v)) session-id)))
            (emagent-fixture-views fixture)))

(defun emagent-fixture--new-view (fixture)
  "Return a new chat view on the connection of FIXTURE."
  (let ((view (emagent--make-view (emagent-fixture-connection fixture) temporary-file-directory)))
    (push view (emagent-fixture-views fixture))
    view))

(defun emagent-fixture--client-action (fixture message)
  "Make the client of FIXTURE send what the recorded client MESSAGE was.
Initialize and replies to agent requests happen by themselves."
  (let* ((params (plist-get message :params))
         (id (plist-get params :sessionId))
         (connection (emagent-fixture-connection fixture))
         (view (and id (emagent-fixture--view-of fixture id))))
    (pcase (plist-get message :method)
      ("session/new" (emagent--new-session (emagent-fixture--new-view fixture)))
      ((and (or "session/load" "session/resume") method)
       (let ((view (emagent-fixture--new-view fixture)))
         (if (equal method "session/load")
             (emagent-acp-session-load connection id temporary-file-directory
                                       :on-subscribe (lambda (s) (emagent--attach view s)))
           (emagent-acp-session-resume connection id temporary-file-directory
                                       :on-success (lambda (s) (emagent--attach view s))))))
      ("session/prompt"
       (when view
         (emagent-acp-prompt (emagent--view-session view)
                             (append (plist-get params :prompt) nil))))
      ("session/cancel"
       (when view (emagent-acp-cancel (emagent--view-session view))))
      ("session/set_config_option"
       (when view
         (emagent-acp-set-config-option (emagent--view-session view)
                                        (plist-get params :configId)
                                        (plist-get params :value)))))))

(defun emagent-fixture--replay (file)
  "Replay FILE in chat views, in the recorded order; return (FIXTURE VIEWS)."
  (let* ((fixture (emagent-fixture--make))
         (pair (emagent-test-rpc)) (rpc (car pair)) (wire (cdr pair))
         (emagent-permission-policy 'allow)
         (emagent-turn-end-functions nil)
         (emagent-acp-fs-confirm-function (lambda (&rest _) nil))
         (emagent-acp-terminal-confirm-function (lambda (&rest _) nil)))
    (setf (emagent-fixture-wire fixture) wire
          (emagent-fixture-rpc fixture) rpc
          (emagent-fixture-connection fixture)
          (emagent-acp-connect :rpc rpc :name "fixture"
                               :permission-handler #'emagent--permission-handler))
    (dolist (entry (emagent-acp-traffic-read file))
      (let ((message (cdr entry)))
        (pcase (car entry)
          ('out
           (when (and (plist-member message :id) (plist-get message :method))
             (emagent-fixture--note-request fixture message))
           (emagent-fixture--client-action fixture message))
          ('in
           (if (and (plist-member message :id) (not (plist-get message :method)))
               ;; A response: give it the id of the client's own request.
               (when-let* ((id (emagent-fixture--client-id fixture (plist-get message :id))))
                 (emagent-test-feed rpc (plist-put (copy-sequence message) :id id)))
             (emagent-test-feed rpc message))))))
    (let ((views (emagent-fixture-views fixture)))
      (dolist (view views) (emagent--render view t))
      (list fixture views))))

(defun emagent-fixture--recorded-out (file)
  "Return the client messages recorded in FILE."
  (mapcar #'cdr (seq-filter (lambda (e) (eq (car e) 'out)) (emagent-acp-traffic-read file))))

(ert-deftest emagent-fixtures-exist ()
  "There are live fixtures for every agent of the live suite."
  (let ((agents (seq-uniq (mapcar (lambda (f) (car (split-string (file-name-nondirectory f) "-")))
                                  (emagent-fixture--files)))))
    (dolist (agent '("claude" "codex" "agy"))
      (should (member agent agents)))))

(ert-deftest emagent-fixtures-replay ()
  "Every live fixture replays without faults into well-formed Org."
  (let ((emagent-history-file (make-temp-file "emagent-history"))
        (emagent--history-loaded t) (emagent-history nil))
    (unwind-protect
        (dolist (file (emagent-fixture--files))
          (ert-info ((file-name-nondirectory file) :prefix "Fixture: ")
            (pcase-let ((`(,fixture ,views) (emagent-fixture--replay file)))
              (unwind-protect
                  (let ((connection (emagent-fixture-connection fixture))
                        (sent (emagent-test-wire-messages (emagent-fixture-wire fixture))))
                    (should (eq (emagent-acp-connection-state connection) 'ready))
                    (should (= 0 (emagent-acp-connection-violations connection)))
                    (when (seq-some (lambda (m) (member (plist-get m :method)
                                                        '("session/new" "session/load" "session/resume")))
                                    (emagent-fixture--recorded-out file))
                      (should views))
                    ;; The client never sends _meta.
                    (should-not (seq-some #'emagent-fixture--tree-has-meta-p sent))
                    ;; Gated methods are sent only when advertised.
                    (dolist (message sent)
                      (pcase (plist-get message :method)
                        ("session/load"
                         (should (emagent-acp-agent-capability connection :loadSession)))
                        ("session/resume"
                         (should (emagent-acp-agent-capability connection :sessionCapabilities :resume)))
                        ("session/close"
                         (should (emagent-acp-agent-capability connection :sessionCapabilities :close)))))
                    (dolist (view views)
                      (let ((body (with-current-buffer (emagent--view-buffer view)
                                    (buffer-substring-no-properties (point-min)
                                                                    (point-max)))))
                        (should (emagent-test--org-well-formed-p body))
                        (should-not (string-search "\e" body))))
                    ;; With a recorded prompt turn, some session got agent
                    ;; output: text or a tool call.
                    (when (seq-some (lambda (m) (equal (plist-get m :method) "session/prompt"))
                                    (emagent-fixture--recorded-out file))
                     (should (seq-some (lambda (view)
                                        (seq-some (lambda (e) (or (emagent-acp-tool-call-p e)
                                                                  (and (eq (emagent-acp-message-role e) 'agent)
                                                                       (> (length (emagent-acp-message-text e)) 0))))
                                                  (emagent-acp-session-transcript (emagent--view-session view))))
                                      views))))
                (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
                  (dolist (view views) (kill-buffer (emagent--view-buffer view))))))))
      (delete-file emagent-history-file))))

(defun emagent-fixture--kind (file)
  "Return the live test name of FILE, for example \"cancel\"."
  (let ((name (file-name-base file)))
    (string-trim-right (substring name (1+ (string-search "-" name))) "-[0-9]+")))

(defun emagent-fixture--bodies (views)
  "Return the transcript text of every view in VIEWS, joined."
  (mapconcat (lambda (view)
               (with-current-buffer (emagent--view-buffer view)
                 (buffer-substring-no-properties (point-min) (point-max))))
             views "\n"))

(ert-deftest emagent-fixtures-replay-content ()
  "Each kind of live test leaves its mark in the replayed chat."
  (let ((emagent-history-file (make-temp-file "emagent-history"))
        (emagent--history-loaded t) (emagent-history nil))
    (unwind-protect
        (dolist (file (emagent-fixture--files))
          (ert-info ((file-name-nondirectory file) :prefix "Fixture: ")
            (pcase-let ((`(,fixture ,views) (emagent-fixture--replay file)))
              (unwind-protect
                  (let ((body (emagent-fixture--bodies views))
                        (sent (mapcar (lambda (m) (plist-get m :method))
                                      (emagent-test-wire-messages (emagent-fixture-wire fixture)))))
                    (pcase (emagent-fixture--kind file)
                      ("turn-with-tool" (should (string-match-p "^\\*\\* ✓ " body)))
                      ("cancel"
                       (should (member "session/cancel" sent))
                       (should (string-search ": Stopped: cancelled" body))
                       (should-not (string-match-p "^\\*\\* ▸ " body)))
                      ("two-sessions"
                       (should (= 2 (length views)))
                       (should (string-search "alpha" body))
                       (should (string-search "beta" body)))
                      ("config"
                       (when (member "session/new" sent)
                         (should (= 2 (cl-count "session/set_config_option" sent :test #'equal)))))
                      ("load-or-resume"
                       (when (or (member "session/load" sent) (member "session/resume" sent))
                         (should (string-search "walrus" (downcase body)))))
                      ("permission"
                       (when (string-search "Permission:" body)
                         (should (string-match-p "Permission: .* → " body))))))
                (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
                  (dolist (view views) (kill-buffer (emagent--view-buffer view))))))))
      (delete-file emagent-history-file))))

(provide 'emagent-fixture-test)

;;; emagent-fixture-test.el ends here
