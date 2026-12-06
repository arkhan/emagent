;;; emagent-bench.el --- Benchmarks for emagent -*- lexical-binding: t; -*-

;;; Commentary:

;; Run with `make bench'.  Each benchmark reports the wall time, the
;; GC count and GC time, and, where it applies, the longest single
;; drain.  The targets are in AGENTS.md.  A benchmark fails (exit 1)
;; when it misses its target.

;;; Code:

(require 'cl-lib)
(require 'benchmark)
(require 'emagent-acp-rpc)
(require 'emagent-acp-client)
(require 'emagent-acp-terminal)
(require 'emagent)

(defvar emagent-bench--results nil
  "List of (NAME SECONDS GCS GC-SECONDS MAX-DRAIN TARGET OK).")

(defmacro emagent-bench--measure (&rest body)
  "Run BODY once after a GC; return (SECONDS GCS GC-SECONDS)."
  (declare (indent 0))
  `(progn
     (garbage-collect)
     (benchmark-run 1 ,@body)))

(defun emagent-bench--report (name result target &optional max-drain drain-target)
  "Record NAME with RESULT from `benchmark-run'.
TARGET is the limit in seconds for the total time.  MAX-DRAIN is
the longest drain in seconds, checked against DRAIN-TARGET."
  (let ((ok (and (<= (car result) target)
                 (or (null drain-target) (<= max-drain drain-target)))))
    (push (list name (nth 0 result) (nth 1 result) (nth 2 result)
                max-drain target ok)
          emagent-bench--results)
    (message "%-44s %8.1f ms  gc %3d (%6.1f ms)%s  target %5.0f ms  %s"
             name (* 1000 (nth 0 result)) (nth 1 result) (* 1000 (nth 2 result))
             (if max-drain (format "  max drain %5.1f ms" (* 1000 max-drain)) "")
             (* 1000 target) (if ok "ok" "MISSED"))))

(defun emagent-bench--timed-drains (rpc)
  "Drain RPC the way the timer does; return the longest drain in seconds."
  (let ((max 0.0))
    (while (emagent-acp-rpc-queue-head rpc)
      (when (emagent-acp-rpc-timer rpc)
        (cancel-timer (emagent-acp-rpc-timer rpc))
        (setf (emagent-acp-rpc-timer rpc) nil))
      (let ((start (float-time)))
        (emagent-acp-rpc--drain rpc)
        (setq max (max max (- (float-time) start)))))
    (when (emagent-acp-rpc-timer rpc)
      (cancel-timer (emagent-acp-rpc-timer rpc))
      (setf (emagent-acp-rpc-timer rpc) nil))
    max))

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
       (dolist (read reads) (emagent-acp-rpc-receive rpc read)))
     0.050)
    (when (emagent-acp-rpc-timer rpc) (cancel-timer (emagent-acp-rpc-timer rpc)))))

(defun emagent-bench-dispatch-10k ()
  "Route 10k queued notifications with the real drain and its budget."
  (let* ((count 0)
         (rpc (emagent-acp-rpc-make
               :send-function #'ignore
               :notification-handler (lambda (&rest _) (cl-incf count))))
         max-drain)
    (dotimes (i 10000)
      (emagent-acp-rpc-receive rpc (emagent-bench--update-line "s" (number-to-string i))))
    (emagent-bench--report
     "dispatch: route 10k messages"
     (emagent-bench--measure (setq max-drain (emagent-bench--timed-drains rpc)))
     0.050 max-drain 0.015)
    (cl-assert (= count 10000))))

(defun emagent-bench-stream-1mb ()
  "Feed 1 MB of agent text as 4-character chunks in 4 KB reads."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore
                                    :notification-handler #'ignore))
         (text (make-string (* 1024 1024) ?a))
         (stream (mapconcat (lambda (c) (emagent-bench--update-line "s" c))
                            (emagent-bench--chunked text 4) ""))
         (reads (emagent-bench--chunked stream 4096))
         max-drain)
    (emagent-bench--report
     (format "stream: 1 MB as 4-char chunks (%d msgs)" (/ (length text) 4))
     (emagent-bench--measure
       (dolist (read reads)
         (emagent-acp-rpc-receive rpc read)
         (when (emagent-acp-rpc-timer rpc)
           (setq max-drain (max (or max-drain 0) (emagent-bench--timed-drains rpc))))))
     2.0 max-drain 0.015)))

(defun emagent-bench-tool-calls-500 ()
  "Reduce 500 tool calls, each with 3 updates, through the client."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore))
         (connection (emagent-acp-connect :rpc rpc))
         (session (emagent-acp-session--make :id "s" :connection connection))
         (lines nil) max-drain)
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
     "client: 500 tool calls x 4 updates"
     (emagent-bench--measure
       (dolist (line lines) (emagent-acp-rpc-receive rpc line))
       (setq max-drain (emagent-bench--timed-drains rpc)))
     0.200 max-drain 0.015)
    (cl-assert (= (hash-table-count (emagent-acp-session-tool-calls session)) 500))))

(defun emagent-bench-sessions-8 ()
  "Stream 8 sessions at the same time on one connection."
  (let* ((rpc (emagent-acp-rpc-make :send-function #'ignore))
         (connection (emagent-acp-connect :rpc rpc))
         (ids (cl-loop for i below 8 collect (format "s%d" i)))
         (lines nil) max-drain)
    (dolist (id ids)
      (puthash id (emagent-acp-session--make :id id :connection connection)
               (emagent-acp-connection-sessions connection)))
    (dotimes (i 5000)
      (dolist (id ids)
        (push (emagent-bench--update-line id (format "w%d " i)) lines)))
    (setq lines (nreverse lines))
    (emagent-bench--report
     "client: 8 sessions x 5000 chunks"
     (emagent-bench--measure
       (dolist (read (emagent-bench--chunked (apply #'concat lines) 4096))
         (emagent-acp-rpc-receive rpc read)
         (when (emagent-acp-rpc-timer rpc)
           (setq max-drain (max (or max-drain 0) (emagent-bench--timed-drains rpc))))))
     0.500 max-drain 0.015)))

(defun emagent-bench-terminal-10mb ()
  "Append 10 MB of terminal output in 4 KB reads to a 1 MB limit."
  (let* ((terminal (emagent-acp-terminal--make :limit (* 1024 1024)))
         (read (make-string 4096 ?o))
         (max-append 0.0))
    (emagent-bench--report
     "terminal: 10 MB output, 1 MB limit"
     (emagent-bench--measure
       (dotimes (_ 2560)
         (let ((start (float-time)))
           (emagent-acp-terminal--append terminal read)
           (setq max-append (max max-append (- (float-time) start))))))
     1.0 max-append 0.015)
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

(defun emagent-bench--run-ui (rpc views reads)
  "Feed READS to RPC as the event loop does; render VIEWS on their timers.
Return the longest single drain or render in seconds."
  (let ((max 0.0))
    (dolist (read reads)
      (emagent-acp-rpc-receive rpc read)
      (setq max (max max (emagent-bench--timed-drains rpc)))
      ;; A render is due once per interval; here once per 4 KB read
      ;; is more often than real time would do it.
      (dolist (view views)
        (when (emagent--view-timer view)
          (let ((start (float-time)))
            (emagent--render view)
            (setq max (max max (- (float-time) start)))))))
    (dolist (view views)
      (emagent--render view t))
    max))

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
  "Return the 4 KB reads that stream about SIZE characters of Markdown to session s."
  (emagent-bench--chunked
   (mapconcat (lambda (c) (emagent-bench--update-line "s" c))
              (emagent-bench--chunked (emagent-bench--markdown size) 4096) "")
   4096))

(defun emagent-bench-ui-stream-1mb ()
  "Stream 1 MB of Markdown in 4 KB chunks into an Org chat buffer."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (reads (emagent-bench--stream-reads (* 1024 1024)))
               (max-drain nil))
    (emagent-bench--report
     "ui: 1 MB Markdown, 4 KB chunks, Org buffer"
     (emagent-bench--measure
       (setq max-drain (emagent-bench--run-ui rpc (list view) reads)))
     0.250 max-drain 0.015)
    (with-current-buffer (emagent--view-buffer view)
      (cl-assert (> (buffer-size) (* 1000 1000))))
    (emagent-bench--kill (list view))))

(defun emagent-bench-ui-tool-calls-500 ()
  "Render 500 tool calls with 3 updates each in an Org chat buffer."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (lines nil) (max-drain nil))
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
    (emagent-bench--report
     "ui: 500 tool calls x 3 updates, Org buffer"
     (emagent-bench--measure
       (setq max-drain (emagent-bench--run-ui
                        rpc (list view)
                        (emagent-bench--chunked (apply #'concat (nreverse lines)) 4096))))
     0.200 max-drain 0.015)
    (with-current-buffer (emagent--view-buffer view)
      (cl-assert (= 500 (how-many "^\\*\\* ✓ Run command" (point-min) (point-max)))))
    (emagent-bench--kill (list view))))

(defun emagent-bench-ui-sessions-8 ()
  "Stream 8 sessions on one connection into 8 Org chat buffers."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (ids (cl-loop for i below 8 collect (format "s%d" i)))
               (views (mapcar (lambda (id) (emagent-bench--chat rpc connection id)) ids))
               (line (emagent-bench--markdown 200))
               (lines nil) (max-drain nil))
    (dotimes (_ 500)
      (dolist (id ids)
        (push (emagent-bench--update-line id line) lines)))
    (emagent-bench--report
     "ui: 8 sessions x 100 KB, 8 Org buffers"
     (emagent-bench--measure
       (setq max-drain (emagent-bench--run-ui
                        rpc views
                        (emagent-bench--chunked (apply #'concat (nreverse lines)) 4096))))
     1.0 max-drain 0.015)
    (emagent-bench--kill views)))

(defun emagent-bench-ui-visible-window ()
  "Stream 1 MB into a chat that a window shows, with point in the input."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (window (selected-window))
               (old (window-buffer window))
               (reads (emagent-bench--stream-reads (* 1024 1024)))
               (max-drain nil))
    (unwind-protect
        (progn
          (set-window-buffer window (emagent--view-buffer view))
          (with-current-buffer (emagent--view-buffer view)
            (goto-char (point-max))
            (set-window-point window (point-max)))
          (emagent-bench--report
           "ui: 1 MB into a visible window (input in view)"
           (emagent-bench--measure
             (setq max-drain (emagent-bench--run-ui rpc (list view) reads)))
           0.250 max-drain 0.015))
      (set-window-buffer window old)
      (emagent-bench--kill (list view)))))

(defun emagent-bench-ui-long-run ()
  "Stream 8 MB into one chat whose transcript is capped; the buffer stays bounded."
  (pcase-let* ((`(,rpc . ,connection) (emagent-bench--connection))
               (view (emagent-bench--chat rpc connection "s"))
               (emagent-transcript-max-size 500000)
               (max-drain 0.0))
    (emagent-bench--report
     "ui: 8 MB into a chat capped at 500 KB"
     (emagent-bench--measure
       (dotimes (_ 8)
         (setq max-drain
               (max max-drain (emagent-bench--run-ui
                               rpc (list view)
                               (emagent-bench--stream-reads (* 1024 1024)))))))
     1.5 max-drain 0.020)
    (with-current-buffer (emagent--view-buffer view)
      (cl-assert (< (buffer-size) 560000))
      (cl-assert (> (emagent--view-trimmed view) (* 7 1024 1024))))
    (emagent-bench--kill (list view))))

(defun emagent-bench-batch ()
  "Run all benchmarks, print the results, and exit."
  (message "emagent benchmarks (Emacs %s)" emacs-version)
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
  (emagent-bench-ui-visible-window)
  (emagent-bench-ui-long-run)
  (kill-emacs (if (cl-every (lambda (r) (nth 6 r)) emagent-bench--results) 0 1)))

(provide 'emagent-bench)

;;; emagent-bench.el ends here
