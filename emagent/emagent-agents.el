;;; emagent-agents.el --- The agent registry of emagent -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Kailash Sethuraman

;; Author: Kailash Sethuraman
;; Keywords: tools, processes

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

;; The list of ACP agents that `emagent' can start.  This is the only
;; package file that may name an agent (docs/CONFORMANCE.md rule 2).
;; An entry holds only how to start the agent: no behavior depends on
;; which agent it is.

;;; Code:

(defgroup emagent nil
  "Chat with ACP agents in Org buffers."
  :group 'tools
  :prefix "emagent-")

(defcustom emagent-agents
  '(("Claude" :command ("npx" "-y" "@agentclientprotocol/claude-agent-acp"))
    ("Codex" :command ("npx" "-y" "@agentclientprotocol/codex-acp"))
    ("Antigravity" :command ("agy" "acp")))
  "The ACP agents that `emagent' can start.
Each entry is (NAME . PLIST).  PLIST has `:command', a list of
strings, and optionally `:environment', a list of \"VAR=VALUE\"
strings added to the environment of the agent."
  :type '(alist :key-type (string :tag "Name")
                :value-type (plist :options ((:command (repeat string))
                                             (:environment (repeat string)))))
  :group 'emagent)

(defcustom emagent-default-agent nil
  "The name of the agent that `emagent' starts without asking.
When nil, `emagent' asks, with the last used agent as the default."
  :type '(choice (const :tag "Ask" nil) string)
  :group 'emagent)

(defun emagent-agent (name)
  "Return the registry plist of the agent NAME, or nil."
  (cdr (assoc name emagent-agents)))

(provide 'emagent-agents)

;;; emagent-agents.el ends here
