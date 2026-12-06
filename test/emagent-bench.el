;;; emagent-bench.el --- Benchmarks for emagent -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Run with `make bench'.  Each benchmark reports the wall time, the
;; GC count and GC time, and the longest call in each measured phase.
;; A +GC suffix means that GC ran during that call.  The pause limit
;; applies to dispatch, render and terminal append.  Filter peaks are
;; diagnostic.  These batch replays do not measure interactive redisplay.

;;; Code:

(require 'cl-lib)
(require 'benchmark)
(require 'emagent-acp-rpc)
(require 'emagent-acp-client)
(require 'emagent-acp-terminal)
(require 'emagent)

(defvar emagent-bench--results nil
  "Pass or fail for each benchmark.")

(defvar emagent-bench--peaks nil
  "Per-phase records (PHASE SECONDS HAD-GC) for the current workload.")

(defmacro emagent-bench--time (phase &rest body)
  "Time one invocation of BODY in PHASE."
  (declare (indent 1))
  `(let ((record (assq ,phase emagent-bench--peaks))
         (before gcs-done)
         (start (float-time)))
     ,@body
     (let ((elapsed (- (float-time) start)))
       (when (> elapsed (cadr record))
         (setcar (cdr record) elapsed)
         (setcar (cddr record) (> gcs-done before))))))

(defmacro emagent-bench--measure (&rest body)
  "Run BODY after a GC and return its benchmark result and phase peaks."
  (declare (indent 0))
  `(let ((emagent-bench--peaks (copy-tree '((filter 0.0 nil) (dispatch 0.0 nil)
                                             (render 0.0 nil) (append 0.0 nil)))))
     (garbage-collect)
     (list (benchmark-run 1 ,@body) emagent-bench--peaks)))

(defun emagent-bench--report (name result target &optional pause-target)
  "Print NAME and RESULT with total TARGET and optional PAUSE-TARGET in seconds."
  (pcase-let* ((`((,seconds ,gcs ,gc-time) ,peaks) result)
               (ok (and (<= seconds target)
                        (cl-every (lambda (peak)
                                    (or (null pause-target) (eq (car peak) 'filter)
                                        (<= (cadr peak) pause-target)))
                                  peaks))))
    (push ok emagent-bench--results)
    (message "%s   %.1f / %.0f ms   GC %d (%.1f ms)   %s"
             name (* 1000 seconds) (* 1000 target) gcs (* 1000 gc-time)
             (if ok "ok" "MISSED"))
    (message "    maxima in ms   %s%s"
             (mapconcat (lambda (peak)
                          (format "%s %.2f%s" (car peak) (* 1000 (cadr peak))
                                  (if (nth 2 peak) "+GC" "")))
                        (seq-filter (lambda (peak) (> (cadr peak) 0)) peaks) "   ")
             (if pause-target (format "   pause limit %.0f ms" (* 1000 pause-target)) ""))))

(defun emagent-bench--timed-drains (rpc)
  "Time each budgeted dispatch of RPC separately."
  (while (emagent-acp-rpc-queue-head rpc)
    (when (emagent-acp-rpc-timer rpc)
      (cancel-timer (emagent-acp-rpc-timer rpc))
      (setf (emagent-acp-rpc-timer rpc) nil))
    (emagent-bench--time 'dispatch (emagent-acp-rpc--drain rpc))))

(defun emagent-bench--receive (rpc read)
  "Measure a single filter call for READ on RPC."
  (emagent-bench--time 'filter (emagent-acp-rpc-receive rpc read)))

(defun emagent-bench--update-line (session text)
  "Return one session/update line for SESSION with chunk TEXT."
  (concat (emagent-acp-json-serialize
           (list :jsonrpc "2.0" :method "session/update"
                 :params (list :sessionId session
                               :update (list :sessionUpdate "agent_message_chunk"
                                             :content (list :type "text" :text text)))))
          "\n"))

(defun emagent-bench--chunked (text size)
  "Split TEXT into a list of strings of SIZE characters."
  (let ((chunks nil) (i 0) (n (length text)))
    (while (< i n)
      (push (substring text i (min n (+ i size))) chunks)
      (setq i (+ i size)))
    (nreverse chunks)))

(defun emagent-bench-filter-10k ()
  "Parse and queue 10k small messages, as the process filter does."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore))
         (stream (apply #'concat
                        (cl-loop for i below 10000
                                 collect (emagent-bench--update-line
                                          "sess_1" (format "chunk %d " i)))))
         ;; Real reads are at most `read-process-output-max' bytes.
         (reads (emagent-bench--chunked stream read-process-output-max)))
    (emagent-bench--report
     "filter: parse+queue 10k messages"
     (emagent-bench--measure
       (dolist (read reads) (emagent-bench--receive rpc read)))
     0.050)
    (when (emagent-acp-rpc-timer rpc) (cancel-timer (emagent-acp-rpc-timer rpc)))))

(defun emagent-bench-dispatch-10k ()
  "Route 10k queued notifications with the real drain and its budget."
  (let* ((count 0)
         (rpc (emagent-acp-rpc-make
               :send-function #'ignore
               :notification-handler (lambda (&rest _) (cl-incf count)))))
    (dotimes (i 10000)
      (emagent-acp-rpc-receive rpc (emagent-bench--update-line "s" (number-to-string i))))
    (emagent-bench--report
     "dispatch: route 10k messages"
     (emagent-bench--measure (emagent-bench--timed-drains rpc))
     0.050 0.015)
    (cl-assert (= count 10000))))

(defun emagent-bench-stream-1mb ()
  "Feed 1 MB of agent text in 4-character chunks, reading 4 KB at a time."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore
                                    :notification-handler #'ignore))
         (text (make-string (* 1024 1024) ?a))
         (stream (mapconcat (lambda (c) (emagent-bench--update-line "s" c))
                            (emagent-bench--chunked text 4) ""))
         (reads (emagent-bench--chunked stream 4096)))
    (emagent-bench--report
     (format "stream: 1 MB as 4-char chunks (%d msgs)" (/ (length text) 4))
     (emagent-bench--measure
       (dolist (read reads)
         (emagent-bench--receive rpc read)
         (when (emagent-acp-rpc-timer rpc)
           (emagent-bench--timed-drains rpc))))
     2.0 0.015)))

(defun emagent-bench-tool-calls-500 ()
  "Exercise the client reducer with 500 tools.
Send a tool call and three updates per tool."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore))
         (connection (emagent-acp-connect :rpc rpc))
         (session (emagent-acp-session--make :id "s" :connection connection))
         (lines nil))
    (puthash "s" session (emagent-acp-connection-sessions connection))
    (dotimes (i 500)
      (let ((id (format "t%d" i)))
        (dolist (update (list (list :sessionUpdate "tool_call" :toolCallId id
                                    :title "cmd" :kind "execute" :status "pending")
                              (list :sessionUpdate "tool_call_update" :toolCallId id
                                    :status "in_progress")
                              (list :sessionUpdate "tool_call_update" :toolCallId id
                                    :rawInput (list :command "ls"))
                              (list :sessionUpdate "tool_call_update" :toolCallId id
                                    :status "completed"
                                    :content (vector (list :type "content"
                                                           :content (list :type "text"
                                                                          :text "out"))))))
          (push (concat (emagent-acp-json-serialize
                         (list :jsonrpc "2.0" :method "session/update"
                               :params (list :sessionId "s" :update update)))
                        "\n")
                lines))))
    (setq lines (nreverse lines))
    (emagent-bench--report
     "client: 500 tool calls, 3 updates each"
     (emagent-bench--measure
       (dolist (line lines) (emagent-bench--receive rpc line))
       (emagent-bench--timed-drains rpc))
     0.200 0.015)
    (cl-assert (= (hash-table-count (emagent-acp-session-tool-calls session)) 500))))

(defun emagent-bench-sessions-8 ()
  "Stream 8 sessions at the same time on one connection."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore))
         (connection (emagent-acp-connect :rpc rpc))
         (ids (cl-loop for i below 8 collect (format "s%d" i)))
         (lines nil))
    (dolist (id ids)
      (puthash id (emagent-acp-session--make :id id :connection connection)
               (emagent-acp-connection-sessions connection)))
    (dotimes (i 5000)
      (dolist (id ids)
        (push (emagent-bench--update-line id (format "w%d " i)) lines)))
    (setq lines (nreverse lines))
    (let ((reads (emagent-bench--chunked (apply #'concat lines) 4096)))
      (emagent-bench--report
       "client: 8 sessions x 5000 chunks"
       (emagent-bench--measure
         (dolist (read reads)
           (emagent-bench--receive rpc read)
           (when (emagent-acp-rpc-timer rpc)
             (emagent-bench--timed-drains rpc))))
       0.500 0.015))))

(defun emagent-bench-terminal-10mb ()
  "Append 10 MB of terminal output 4 KB at a time with a 1 MB limit."
  (let* ((terminal (emagent-acp-terminal--make :limit (* 1024 1024)))
         (read (make-string 4096 ?o)))
    (emagent-bench--report
     "terminal: 10 MB output, 1 MB limit"
     (emagent-bench--measure
       (dotimes (_ 2560)
         (emagent-bench--time 'append (emagent-acp-terminal--append terminal read))))
     1.0 0.015)
    (cl-assert (<= (emagent-acp-terminal-bytes terminal) (* 1024 1024)))))

(defun emagent-bench--chat (rpc connection id)
  "Return a chat view on CONNECTION (transport RPC) with session ID."
  (let ((view (emagent--make-view connection temporary-file-directory)))
    (emagent--new-session view)
    (emagent-acp-rpc-receive
     rpc (concat (emagent-acp-json-serialize
                  (list :jsonrpc "2.0" :id (1- (emagent-acp-rpc-next-id rpc))
                        :result (list :sessionId id)))
                 "\n"))
    (emagent-acp-rpc-drain-now rpc)
    (emagent--render view t)
    view))

(defun emagent-bench--connection ()
  "Return (RPC . CONNECTION), ready, on a fake transport."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore))
         (connection (emagent-acp-connect :rpc rpc :name "bench")))
    (emagent-acp-rpc-receive
     rpc (concat (emagent-acp-json-serialize
                  (list :jsonrpc "2.0" :id 0
                        :result (list :protocolVersion 1 :agentCapabilities nil)))
                 "\n"))
    (emagent-acp-rpc-drain-now rpc)
    (cons rpc connection)))

(defun emagent-bench--run-ui (rpc views reads &optional reads-per-render)
  "Replay traffic through RPC and render VIEWS.
Feed READS one at a time and render after each group of READS-PER-RENDER.
The default is one, a stress case that forces frequent Org edits."
  (let ((count 0))
    (dolist (read reads)
      (emagent-bench--receive rpc read)
      (emagent-bench--timed-drains rpc)
      (when (= (cl-incf count) (or reads-per-render 1))
        (setq count 0)
        (dolist (view views)
          (when (emagent--view-timer view)
            (emagent-bench--time 'render (emagent--render view)))))))
  (dolist (view views)
    (emagent-bench--time 'render (emagent--render view t))))

(defun emagent-bench--kill (views)
  "Kill the buffers of VIEWS."
  (dolist (view views)
    (cl-letf (((symbol-function 'yes-or-no-p) (lambda (&rest _) t)))
      (kill-buffer (emagent--view-buffer view)))))

(defun emagent-bench--markdown (size)
  "Return about SIZE characters of Markdown with prose, code and lists."
  (let ((para (concat "Some **bold** text with `code` and a [link](https://example.org).\n"
                      "- a list item with more words in it\n"
                      "```elisp\n(defun f (x) (* x 2))\n```\n\n"))
        (parts nil) (n 0))
    (while (< n size)
      (push para parts)
      (setq n (+ n (length para))))
    (apply #'concat parts)))

(defun emagent-bench--stream-reads (size)
  "Split a stream of about SIZE Markdown characters for session s into 4 KB pieces."
  (emagent-bench--chunked
   (mapconcat (lambda (c) (emagent-bench--update-line "s" c))
              (emagent-bench--chunked (emagent-bench--markdown size) 4096) "")
   4096))

(defun emagent-bench-ui-stream-1mb ()
  "Stream 1 MB of Markdown in 4 KB chunks into an Org chat buffer."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (reads (emagent-bench--stream-reads (* 1024 1024))))
    (emagent-bench--report
     "ui: 1 MB Markdown, 4 KB chunks, Org buffer"
     (emagent-bench--measure
       (emagent-bench--run-ui rpc (list view) reads))
     0.250 0.015)
    (with-current-buffer (emagent--view-buffer view)
      (cl-assert (> (buffer-size) (* 1000 1000))))
    (emagent-bench--kill (list view))))

(defun emagent-bench-ui-tool-calls-500 ()
  "Render 500 tools in an Org chat buffer.
Send a tool call and two updates per tool."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (lines nil))
    (dotimes (i 500)
      (let ((id (format "t%d" i)))
        (dolist (update (list (list :sessionUpdate "tool_call" :toolCallId id
                                    :title (format "Run command %d" i) :kind "execute"
                                    :status "pending" :rawInput (list :command "ls -la"))
                              (list :sessionUpdate "tool_call_update" :toolCallId id
                                    :status "in_progress")
                              (list :sessionUpdate "tool_call_update" :toolCallId id
                                    :status "completed"
                                    :content (vector (list :type "content"
                                                           :content (list :type "text"
                                                                          :text "total 0\nfile-a\nfile-b\n"))))))
          (push (concat (emagent-acp-json-serialize
                         (list :jsonrpc "2.0" :method "session/update"
                               :params (list :sessionId "s" :update update)))
                        "\n")
                lines))))
    (let ((reads (emagent-bench--chunked (apply #'concat (nreverse lines)) 4096)))
      (emagent-bench--report
       "ui: 500 tool calls, 3 notifications each"
       (emagent-bench--measure
         (emagent-bench--run-ui rpc (list view) reads))
       0.200 0.015))
    (with-current-buffer (emagent--view-buffer view)
      (cl-assert (= 500 (how-many "^\\*\\* ✓ Run command" (point-min) (point-max)))))
    (emagent-bench--kill (list view))))

(defun emagent-bench-ui-sessions-8 (&optional cadence)
  "Stream eight sessions into separate Org buffers.
Render after every CADENCE transport reads, defaulting to one."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (ids (cl-loop for i below 8 collect (format "s%d" i)))
               (views (mapcar (lambda (id) (emagent-bench--chat rpc connection id)) ids))
               (reads-per-render (or cadence 1))
               (line (emagent-bench--markdown 200))
               (lines nil))
    (dotimes (seq 500)
      (dolist (id ids)
        (push (emagent-bench--update-line id (format "%s/%03d %s" id seq line))
              lines)))
    (let ((reads (emagent-bench--chunked (apply #'concat (nreverse lines)) 4096)))
      (emagent-bench--report
       (format "ui: 8 chats, %d × 4 KB per render cycle" reads-per-render)
       (emagent-bench--measure
         (emagent-bench--run-ui rpc views reads reads-per-render))
       1.0 0.015))
    (let ((org (emagent-org-convert-string (emagent-org-converter-make) line)))
      (cl-mapc
       (lambda (id view)
         (with-current-buffer (emagent--view-buffer view)
           (let ((expected (concat "* Assistant\n"
                                   (mapconcat (lambda (seq) (format "%s/%03d %s" id seq org))
                                              (number-sequence 0 499) "")))
                 (actual (buffer-substring-no-properties
                          (point-min) (emagent--view-output view))))
             (cl-assert (equal expected actual) nil "Unexpected transcript for %s" id))))
       ids views))
    (emagent-bench--kill views)))

(defun emagent-bench-ui-visible-window ()
  "Stream 1 MB into a visible chat window with point in the input."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (window (selected-window))
               (old (window-buffer window))
               (reads (emagent-bench--stream-reads (* 1024 1024))))
    (unwind-protect
        (progn
          (set-window-buffer window (emagent--view-buffer view))
          (with-current-buffer (emagent--view-buffer view)
            (goto-char (point-max))
            (set-window-point window (point-max)))
          (emagent-bench--report
           "ui: 1 MB into a visible window (input in view)"
           (emagent-bench--measure
             (emagent-bench--run-ui rpc (list view) reads))
           0.250 0.015))
      (set-window-buffer window old)
      (emagent-bench--kill (list view)))))

(defun emagent-bench-ui-long-run ()
  "Stream 8 MB into one chat whose transcript is capped; the buffer stays bounded."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (emagent-transcript-max-size 500000)
               (reads (emagent-bench--stream-reads (* 1024 1024))))
    (emagent-bench--report
     "ui: 8 MB into a chat capped at 500 KB"
     (emagent-bench--measure
       (dotimes (_ 8)
         (emagent-bench--run-ui rpc (list view) reads)))
     1.5 0.020)
    (with-current-buffer (emagent--view-buffer view)
      (cl-assert (< (buffer-size) 560000))
      (cl-assert (> (emagent--view-trimmed view) (* 7 1024 1024))))
    (emagent-bench--kill (list view))))

(defun emagent-bench-batch ()
  "Run all benchmarks, print the results, and exit."
  (message "emagent benchmarks (Emacs %s, batch GC threshold %d bytes, percentage %s)"
           emacs-version gc-cons-threshold gc-cons-percentage)
  (message "Total / target.  Filter peaks are diagnostic.  +GC marks a collection during the peak call.")
  ;; The other benchmarks measure rendering, not trimming.
  (setq emagent-transcript-max-size nil)
  (emagent-bench-filter-10k)
  (emagent-bench-dispatch-10k)
  (emagent-bench-stream-1mb)
  (emagent-bench-tool-calls-500)
  (emagent-bench-sessions-8)
  (emagent-bench-terminal-10mb)
  (emagent-bench-ui-stream-1mb)
  (emagent-bench-ui-tool-calls-500)
  (emagent-bench-ui-sessions-8)
  (emagent-bench-ui-sessions-8 4)
  (emagent-bench-ui-visible-window)
  (emagent-bench-ui-long-run)
  (kill-emacs (if (cl-every #'identity emagent-bench--results) 0 1)))

(provide 'emagent-bench)

;;; emagent-bench.el ends here
