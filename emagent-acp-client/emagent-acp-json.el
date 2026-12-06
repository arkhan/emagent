;;; emagent-acp-json.el --- JSON helpers for emagent-acp-client -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Kailash Sethuraman

;; Author: Kailash Sethuraman
;; Keywords: tools, processes

;; This file is part of emagent-acp-client.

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

;; One place for the JSON representation used by the ACP client.
;;
;; Parsed messages are plists.  JSON false is `:false', JSON null is
;; `:null', arrays are vectors.  Objects keep the keys as keywords,
;; for example `:sessionId'.  Parsed objects are never converted again.
;;
;; To serialize, build the same representation.  The traps are:
;;
;;   - nil serializes as {}, so use `emagent-acp-json-empty-array'
;;     (an empty vector) for [] and `:false' for false;
;;   - lists are objects (plists), vectors are arrays.

;;; Code:

(defconst emagent-acp-json-empty-array []
  "The JSON empty array.")

(defsubst emagent-acp-json-parse (string)
  "Parse the JSON text STRING into the ACP plist representation.
Signal `json-parse-error' or `json-end-of-file' for bad input."
  (json-parse-string string
                     :object-type 'plist
                     :array-type 'array
                     :null-object :null
                     :false-object :false))

(defsubst emagent-acp-json-serialize (object)
  "Return OBJECT as one line of JSON text, without a newline.
OBJECT uses the ACP plist representation.  `json-serialize' never
writes a raw newline, because it escapes newlines in strings."
  (json-serialize object :null-object :null :false-object :false))

(defsubst emagent-acp-json-true-p (value)
  "Return non-nil when VALUE is JSON true.
JSON false is `:false' and a missing key is nil, so both are false."
  (eq value t))

(defsubst emagent-acp-json-value (value)
  "Return VALUE, or nil when VALUE is JSON null or absent."
  (if (eq value :null) nil value))

(defun emagent-acp-json-get (object &rest keys)
  "Follow KEYS through the nested plists that start at OBJECT.
Return nil when a key is absent or a value on the way is not an
object.  JSON null is returned as nil."
  (while (and keys (consp object))
    (setq object (plist-get object (pop keys))))
  (if (or keys (eq object :null)) nil object))

(provide 'emagent-acp-json)

;;; emagent-acp-json.el ends here
