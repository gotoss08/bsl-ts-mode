;;; bsl-ts-mode.el --- 1C:Enterprise (BSL) and OneScript, tree-sitter based  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 gotoss08

;; Author: gotoss08
;; URL: https://github.com/gotoss08/bsl-ts-mode
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))
;; Keywords: languages, tree-sitter
;; SPDX-License-Identifier: GPL-3.0-or-later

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

;; Major mode for 1C modules (.bsl) and OneScript (.os):
;;  - highlighting, imenu and defun navigation from tree-sitter;
;;  - 1C queries inside string literals are highlighted as queries;
;;  - indentation is computed from the text, not from the tree, because the
;;    tree of a half-typed block is broken;
;;  - BSL Language Server through eglot.
;;
;; Grammars: M-x bsl-ts-install-grammars (needs git and a C compiler).
;; Server: the newest one downloaded by the VS Code extension is used, see
;; `bsl-ts-lsp-command'.  Start it with M-x eglot.

;;; Code:

(require 'treesit)
(eval-when-compile (require 'rx))

(defvar eglot-server-programs)

(defgroup bsl-ts nil
  "1C:Enterprise (BSL) support."
  :group 'languages
  :prefix "bsl-ts-")

(defcustom bsl-ts-indent-offset 4
  "Width of one indentation level."
  :type 'integer
  :safe #'integerp)

(defcustom bsl-ts-lsp-command nil
  "Command line of BSL Language Server, a list of strings.
When nil, the newest server in `bsl-ts-lsp-vscode-directory' is used,
then `bsl-language-server' from PATH."
  :type '(choice (const :tag "Find automatically" nil)
                 (repeat string)))

(defcustom bsl-ts-lsp-vscode-directory
  "~/.config/Code/User/globalStorage/1c-syntax.language-1c-bsl/bsl-language-server/"
  "Where the VS Code extension keeps its downloaded servers."
  :type 'directory)

(defcustom bsl-ts-lsp-max-heap "2g"
  "Java heap limit of the language server, as in -Xmx.  Nil keeps its own."
  :type '(choice (const :tag "Server default" nil) string))

;;;; Grammars

(defconst bsl-ts--grammar-url "https://github.com/alkoleft/tree-sitter-bsl")
(defconst bsl-ts--grammar-revision "v0.1.7")

(defconst bsl-ts--grammar-sources
  `((bsl ,bsl-ts--grammar-url ,bsl-ts--grammar-revision "grammars/bsl/src")
    ;; The query grammar that also accepts the quotes and the leading `|'.
    (sdbl-embedded ,bsl-ts--grammar-url ,bsl-ts--grammar-revision
                   "editors/zed-bsl/grammars/sdbl-embedded/src")))

(defun bsl-ts-install-grammars ()
  "Download and compile the tree-sitter grammars used by `bsl-ts-mode'."
  (interactive)
  (let ((treesit-language-source-alist bsl-ts--grammar-sources))
    (dolist (source bsl-ts--grammar-sources)
      (treesit-install-language-grammar (car source)))))

;;;; Syntax table

(defvar bsl-ts-mode-syntax-table
  (let ((table (make-syntax-table)))
    (modify-syntax-entry ?_ "_" table)
    (modify-syntax-entry ?/ ". 12" table)
    (modify-syntax-entry ?\n ">" table)
    (modify-syntax-entry ?\" "\"" table)
    (modify-syntax-entry ?\' "\"" table)
    (modify-syntax-entry ?\\ "." table)
    (dolist (char '(?# ?& ?~ ?| ?% ?* ?+ ?- ?< ?> ?=))
      (modify-syntax-entry char "." table))
    table)
  "Syntax table of `bsl-ts-mode'.")

;;;; Highlighting

(defun bsl-ts--fontify-first-word (node override start end &rest _)
  "Highlight the first word of NODE as a keyword.
`Выполнить' has no node of its own.  OVERRIDE, START, END as in
`treesit-font-lock-rules'."
  (let ((beg (treesit-node-start node)))
    (treesit-fontify-with-override
     beg (save-excursion (goto-char beg) (skip-syntax-forward "w") (point))
     'font-lock-keyword-face override start end)))

(defun bsl-ts--fontify-aggregate (node override start end &rest _)
  "Highlight the aggregate function name NODE.
The node includes the opening parenthesis.  OVERRIDE, START, END as in
`treesit-font-lock-rules'."
  (let* ((beg (treesit-node-start node))
         (name-end (save-excursion
                     (goto-char beg) (skip-syntax-forward "w_") (point))))
    (treesit-fontify-with-override
     beg name-end 'font-lock-builtin-face override start end)
    (treesit-fontify-with-override
     name-end (treesit-node-end node) 'default override start end)))

(defun bsl-ts--fontify-query-parameters (node _override start end &rest _)
  "Highlight &Параметр in the query literal NODE between START and END."
  (save-excursion
    (goto-char (max start (treesit-node-start node)))
    (let ((limit (min end (treesit-node-end node))))
      (while (re-search-forward "&\\(?:\\sw\\|\\s_\\)+" limit t)
        (put-text-property (match-beginning 0) (match-end 0)
                           'face 'font-lock-variable-name-face)))))

(eval-and-compile
  (defun bsl-ts--any-case (&rest words)
    "Return a regexp matching WORDS in any letter case.
Tree-sitter predicates in Emacs are case-sensitive."
    (mapconcat (lambda (word)
                 (mapconcat (lambda (c) (format "[%c%c]" (upcase c) (downcase c)))
                            word ""))
               words "\\|")))

(defconst bsl-ts--query-string-regexp
  (concat "\\`\"[[:space:]\n|]*\\(?:"
          (bsl-ts--any-case "выбрать" "select" "уничтожить" "drop")
          "\\)\\(?:[[:space:]\n]\\|\\'\\)")
  "Matches the text of a string literal that holds a 1C query.")

(defvar bsl-ts--font-lock-settings
  (treesit-font-lock-rules
   :language 'bsl
   :feature 'comment
   '((line_comment) @font-lock-comment-face)

   :language 'bsl
   :feature 'string
   '((string) @font-lock-string-face)

   :language 'bsl
   :feature 'definition
   '((procedure_definition name: (identifier) @font-lock-function-name-face)
     (function_definition name: (identifier) @font-lock-function-name-face)
     (parameter name: (identifier) @font-lock-variable-name-face)
     (variable_spec name: (identifier) @font-lock-variable-name-face)
     (var_statement var_name: (identifier) @font-lock-variable-name-face))

   :language 'bsl
   :feature 'keyword
   '([(ADDHANDLER_KEYWORD) (AND_KEYWORD) (ASYNC_KEYWORD) (AWAIT_KEYWORD)
      (BREAK_KEYWORD) (CONTINUE_KEYWORD) (DO_KEYWORD) (EACH_KEYWORD)
      (ELSE_KEYWORD) (ELSIF_KEYWORD) (ENDDO_KEYWORD) (ENDFUNCTION_KEYWORD)
      (ENDIF_KEYWORD) (ENDPROCEDURE_KEYWORD) (ENDTRY_KEYWORD)
      (EXCEPT_KEYWORD) (EXPORT_KEYWORD) (FOR_KEYWORD) (FUNCTION_KEYWORD)
      (GOTO_KEYWORD) (IF_KEYWORD) (IN_KEYWORD) (NEW_KEYWORD) (NOT_KEYWORD)
      (OR_KEYWORD) (PROCEDURE_KEYWORD) (RAISE_KEYWORD)
      (REMOVEHANDLER_KEYWORD) (RETURN_KEYWORD) (THEN_KEYWORD) (TO_KEYWORD)
      (TRY_KEYWORD) (VAL_KEYWORD) (VAR_KEYWORD) (WHILE_KEYWORD)]
     @font-lock-keyword-face
     (execute_statement) @bsl-ts--fontify-first-word
     ;; И, ИЛИ, НЕ come as operators.
     ((operator) @font-lock-keyword-face
      (:match "\\`[[:alpha:]]" @font-lock-keyword-face)))

   :language 'bsl
   :feature 'preprocessor
   '([(PREPROC_IF_KEYWORD) (PREPROC_ELSE_KEYWORD) (PREPROC_ELSIF_KEYWORD)
      (PREPROC_ENDIF_KEYWORD) (PREPROC_REGION_KEYWORD)
      (PREPROC_ENDREGION_KEYWORD) (preproc) (annotation)]
     @font-lock-preprocessor-face
     (preprocessor (PREPROC_REGION_KEYWORD)
                   name: (identifier) @font-lock-doc-face))

   :language 'bsl
   :feature 'constant
   '([(TRUE_KEYWORD) (FALSE_KEYWORD) (UNDEFINED_KEYWORD) (NULL_KEYWORD)]
     @font-lock-constant-face
     (goto_statement (identifier) @font-lock-constant-face)
     (label_statement (identifier) @font-lock-constant-face))

   :language 'bsl
   :feature 'number
   '([(number) (date)] @font-lock-number-face)

   :language 'bsl
   :feature 'type
   '((new_expression type: (identifier) @font-lock-type-face))

   :language 'bsl
   :feature 'function
   '((method_call name: (identifier) @font-lock-function-call-face))

   :language 'bsl
   :feature 'property
   '((property) @font-lock-property-use-face)

   :language 'bsl
   :feature 'operator
   '((operator) @font-lock-operator-face)

   :language 'bsl
   :feature 'delimiter
   '(["(" ")" "[" "]"] @font-lock-bracket-face
     [";" "." ","] @font-lock-delimiter-face)

   ;; Queries: drawn over the string face of the enclosing literal.
   :language 'sdbl-embedded
   :feature 'query
   :override t
   '([(ADD_KEYWORD) (ALLOWED_KEYWORD) (ALL_KEYWORD) (AND_KEYWORD)
      (AS_KEYWORD) (ASC_KEYWORD) (AUTO_ORDER_KEYWORD) (BETWEEN_KEYWORD)
      (BY_KEYWORD) (CASE_KEYWORD) (CAST_KEYWORD) (DATETIME_KEYWORD)
      (DESC_KEYWORD) (DESTROY_KEYWORD) (DISTINCT_KEYWORD) (ELSE_KEYWORD)
      (EMPTY_TABLE_KEYWORD) (END_KEYWORD) (FOR_KEYWORD) (FROM_KEYWORD)
      (FULL_KEYWORD) (GENERAL_KEYWORD) (GROUP_KEYWORD) (HAVING_KEYWORD)
      (HIERARCHY_KEYWORD) (INDEX_KEYWORD) (INNER_KEYWORD) (INTO_KEYWORD)
      (IN_KEYWORD) (IS_KEYWORD) (JOIN_KEYWORD) (LEFT_KEYWORD) (LIKE_KEYWORD)
      (NOT_KEYWORD) (OF_KEYWORD) (ON_KEYWORD) (ONLY_KEYWORD) (OR_KEYWORD)
      (ORDER_KEYWORD) (OUTER_KEYWORD) (PERIODS_KEYWORD)
      (RIGHT_KEYWORD) (SELECT_KEYWORD) (SPECIALCHAR_KEYWORD) (THEN_KEYWORD)
      (TOP_KEYWORD) (TOTALS_KEYWORD) (UNION_KEYWORD) (UPDATE_KEYWORD)
      (WHEN_KEYWORD) (WHERE_KEYWORD)]
     @font-lock-keyword-face
     ;; No REFERENCE_KEYWORD: `Ссылка' is mostly a field, not the operator.
     [(BOOLEAN_TYPE_KEYWORD) (DATE_TYPE_KEYWORD) (NUMBER_TYPE_KEYWORD)
      (STRING_TYPE_KEYWORD) (TYPE_KEYWORD) (VALUE_KEYWORD)]
     @font-lock-type-face
     [(FALSE_KEYWORD) (NULL_KEYWORD) (TRUE_KEYWORD) (UNDEFINED_KEYWORD)]
     @font-lock-constant-face
     [(identifier) (dotted_identifier) (REFERENCE_KEYWORD)
      (comparison_operator) (arithmetic_operator) (sign_operator)
      "(" ")" ";" "." ","]
     @default
     (not_operator) @font-lock-keyword-face
     (function_call name: (identifier) @font-lock-builtin-face)
     (aggregate_function name: (aggregate_function_name)
                         @bsl-ts--fontify-aggregate)
     [(number) (date) (date_time_literal)] @font-lock-number-face
     (string) @font-lock-string-face
     (bsl_string_continuation) @font-lock-delimiter-face
     (line_comment) @font-lock-comment-face)

   ;; By regexp: the grammar fails on parameters named as a keyword, and
   ;; `&Ссылка' is one of the most common ones.
   :language 'bsl
   :feature 'query
   :override t
   `(((string) @bsl-ts--fontify-query-parameters
      (:match ,bsl-ts--query-string-regexp @bsl-ts--fontify-query-parameters))))
  "Tree-sitter font-lock settings of `bsl-ts-mode'.")

;;;; Indentation

(eval-and-compile
  (defun bsl-ts--words (&rest words)
    "Return a regexp matching any of WORDS as whole symbols."
    (regexp-opt words 'symbols)))

(defconst bsl-ts--opener-regexp
  (bsl-ts--words "если" "if" "для" "for" "пока" "while" "попытка" "try"
                 "процедура" "procedure" "функция" "function")
  "Words that open a block.")

(defconst bsl-ts--closer-regexp
  (bsl-ts--words "конецесли" "endif" "конеццикла" "enddo"
                 "конецпопытки" "endtry" "конецпроцедуры" "endprocedure"
                 "конецфункции" "endfunction")
  "Words that close a block.")

(defconst bsl-ts--middle-regexp
  (bsl-ts--words "иначеесли" "elsif" "иначе" "else" "исключение" "except")
  "Words that close one branch of a block and open the next one.")

(defconst bsl-ts--block-regexp
  (concat bsl-ts--opener-regexp "\\|" bsl-ts--closer-regexp))

(defconst bsl-ts--toplevel-regexp
  (concat "&\\|"
          (bsl-ts--words "процедура" "procedure" "функция" "function"
                         "асинх" "async"
                         "конецпроцедуры" "endprocedure"
                         "конецфункции" "endfunction"))
  "What always starts in the first column.")

(defconst bsl-ts--header-regexp
  (concat (bsl-ts--words "процедура" "procedure" "функция" "function")
          "[ \t]+\\(?:\\sw\\|\\s_\\)+[ \t]*"))

(defconst bsl-ts--last-word-regexp
  (concat "\\(?:"
          (bsl-ts--words "тогда" "then" "цикл" "do" "иначе" "else"
                         "попытка" "try" "исключение" "except")
          "\\|" bsl-ts--closer-regexp "\\)\\=")
  "Words after which a statement cannot continue.")

(defun bsl-ts--in-string-p (pos)
  "Non-nil if POS is inside a string literal; the value is its start."
  (let ((state (save-excursion (syntax-ppss pos))))
    (and (nth 3 state) (nth 8 state))))

(defun bsl-ts--previous-code-line ()
  "Move to the first character of the previous line with code.
Skip blank lines, comments, preprocessor lines and the insides of
multi-line strings.  Return nil if there is no such line."
  (let (found)
    (while (and (not found) (zerop (forward-line -1)))
      (let ((string (bsl-ts--in-string-p (point))))
        (if (and string (> (line-beginning-position) string))
            ;; The closing line of a string: continue from its opening line.
            (progn (goto-char string) (beginning-of-line) (forward-line 1))
          (skip-chars-forward " \t")
          (setq found (not (looking-at-p "$\\|//\\|#"))))))
    found))

(defun bsl-ts--code-end ()
  "Return the end of code of the logical line at point.
Trailing comments are excluded; a multi-line string belongs to the line
where it starts."
  (save-excursion
    (end-of-line)
    (while (and (bsl-ts--in-string-p (point)) (not (eobp)))
      (forward-line 1)
      (end-of-line))
    (let ((state (syntax-ppss (point))))
      (when (nth 4 state) (goto-char (nth 8 state))))
    (skip-chars-backward " \t\n")
    (point)))

(defun bsl-ts--line-complete-p ()
  "Non-nil if no statement continues after the code line at point."
  (save-excursion
    (back-to-indentation)
    (or (eq (char-after) ?&)
        (let ((bol (point)))
          (goto-char (bsl-ts--code-end))
          (or (<= (point) bol)
              (memq (char-before) '(?\; ?:))
              (looking-back bsl-ts--last-word-regexp bol)
              ;; The end of a possibly multi-line procedure header.
              (progn
                (when (looking-back (concat (bsl-ts--words "экспорт" "export") "\\=")
                                    bol)
                  (goto-char (match-beginning 0))
                  (skip-chars-backward " \t\n"))
                (and (eq (char-before) ?\))
                     (ignore-errors (backward-sexp) t)
                     (looking-back bsl-ts--header-regexp
                                   (line-beginning-position)))))))))

(defun bsl-ts--statement-start ()
  "Move from a code line to the line where its statement starts."
  (let (done)
    (while (not done)
      (let ((here (point)))
        (if (or (looking-at-p bsl-ts--closer-regexp)
                (looking-at-p bsl-ts--middle-regexp)
                (not (bsl-ts--previous-code-line))
                (bsl-ts--line-complete-p))
            (progn (goto-char here) (setq done t)))))))

(defun bsl-ts--opens-block-p (end)
  "Non-nil if the statement from point to END leaves a block open."
  (save-excursion
    (let ((depth (if (looking-at-p bsl-ts--middle-regexp) 1 0)))
      (while (re-search-forward bsl-ts--block-regexp end t)
        (let ((beg (match-beginning 0)))
          (unless (or (memq (char-before beg) '(?. ?#))
                      (nth 8 (save-excursion (syntax-ppss beg))))
            (setq depth (if (save-excursion
                              (goto-char beg)
                              (looking-at-p bsl-ts--closer-regexp))
                            (max 0 (1- depth))
                          (1+ depth))))))
      (> depth 0))))

(defun bsl-ts--opener-column ()
  "Column of the block that the closing word at point belongs to, or nil."
  (save-excursion
    (let ((depth 1))
      (while (and (> depth 0)
                  (re-search-backward bsl-ts--block-regexp nil t))
        (unless (or (memq (char-before) '(?. ?#))
                    (nth 8 (save-excursion (syntax-ppss (point)))))
          (setq depth (if (looking-at-p bsl-ts--closer-regexp)
                          (1+ depth)
                        (1- depth)))))
      (and (zerop depth) (current-indentation)))))

(defun bsl-ts--string-column (string)
  "Column for the current line inside the literal starting at STRING."
  (when (looking-at-p "[ \t]*\\(?:|\\|//\\)")
    (save-excursion
      (forward-line -1)
      ;; The line above is `|...' of the same literal, or the opening line.
      (when (looking-at-p "[ \t]*$") (goto-char string))
      (current-indentation))))

(defun bsl-ts--column ()
  "Return the indentation column of the current line, nil to keep it."
  (save-excursion
    (beginning-of-line)
    (let ((case-fold-search t)
          (string (bsl-ts--in-string-p (point))))
      (if string
          (bsl-ts--string-column string)
        (skip-chars-forward " \t")
        (cond
         ((looking-at-p bsl-ts--toplevel-regexp) 0)
         ;; Both styles of #Если and #Область inside procedures are common.
         ((looking-at-p "#") nil)
         ((or (looking-at-p bsl-ts--closer-regexp)
              (looking-at-p bsl-ts--middle-regexp))
          (or (bsl-ts--opener-column) 0))
         (t
          (let ((paren (looking-at-p ")"))
                (string (looking-at-p "\"")))
            (if (not (bsl-ts--previous-code-line))
                0
              (let ((previous (point))
                    (complete (bsl-ts--line-complete-p))
                    (end (bsl-ts--code-end)))
                (bsl-ts--statement-start)
                (let ((base (current-indentation)))
                  (cond
                   (complete
                    (+ base (if (bsl-ts--opens-block-p end)
                                bsl-ts-indent-offset 0)))
                   (paren base)
                   ;; Запрос.Текст =
                   ;; "ВЫБРАТЬ
                   ((and string (eq (char-before end) ?=)) base)
                   ((= previous (point)) (+ base bsl-ts-indent-offset))
                   (t (goto-char previous) (current-indentation)))))))))))))

(defun bsl-ts-indent-line ()
  "Indent the current line as BSL code."
  (interactive)
  (let ((column (bsl-ts--column)))
    (if (null column)
        'noindent
      (if (<= (current-column) (current-indentation))
          (indent-line-to column)
        (save-excursion (indent-line-to column))))))

;;;; Navigation

(defun bsl-ts--node-name (node)
  "Return the name of a procedure, function or region NODE."
  (treesit-node-text (treesit-node-child-by-field-name node "name") t))

(defun bsl-ts--region-p (node)
  "Non-nil if NODE is a #Область."
  (equal (treesit-node-type (treesit-node-child node 0))
         "PREPROC_REGION_KEYWORD"))

;;;; Language server

(defun bsl-ts--lsp-vscode-server ()
  "Return the newest server downloaded by the VS Code extension, or nil."
  (car (sort (file-expand-wildcards
              (expand-file-name "v*/bsl-language-server/bin/bsl-language-server"
                                bsl-ts-lsp-vscode-directory))
             (lambda (a b) (string-version-lessp b a)))))

(defun bsl-ts-lsp-contact (&optional _interactive _project)
  "Return the command that starts BSL Language Server, for eglot."
  (let ((command (or bsl-ts-lsp-command
                     (ensure-list (or (bsl-ts--lsp-vscode-server)
                                      (executable-find "bsl-language-server"))))))
    (unless command
      (user-error "BSL Language Server not found, set `bsl-ts-lsp-command'"))
    (if bsl-ts-lsp-max-heap
        ;; _JAVA_OPTIONS wins over the -Xmx written in the launcher's config.
        `("env" ,(concat "_JAVA_OPTIONS=-Xmx" bsl-ts-lsp-max-heap) ,@command)
      command)))

(with-eval-after-load 'eglot
  (add-to-list 'eglot-server-programs
               '((bsl-ts-mode :language-id "bsl") . bsl-ts-lsp-contact)))

;;;; Mode

;;;###autoload
(define-derived-mode bsl-ts-mode prog-mode "BSL"
  "Major mode for 1C:Enterprise modules and OneScript."
  :syntax-table bsl-ts-mode-syntax-table
  (setq-local comment-start "// "
              comment-end ""
              comment-start-skip "//+[ \t]*"
              indent-tabs-mode t
              tab-width bsl-ts-indent-offset
              indent-line-function #'bsl-ts-indent-line
              electric-indent-chars (append '(?\;) electric-indent-chars))
  (if (not (treesit-ready-p 'bsl))
      (message "No BSL grammar, run M-x bsl-ts-install-grammars")
    (setq treesit-primary-parser (treesit-parser-create 'bsl))
    (setq-local treesit-font-lock-feature-list
                '((comment definition)
                  (keyword string preprocessor query)
                  (constant number type function)
                  (property operator delimiter)))
    (if (treesit-ready-p 'sdbl-embedded t)
        (setq-local treesit-font-lock-settings bsl-ts--font-lock-settings
                    treesit-range-settings
                    (treesit-range-rules
                     :embed 'sdbl-embedded
                     :host 'bsl
                     :local t
                     `(((string) @query
                        (:match ,bsl-ts--query-string-regexp @query)))))
      (setq-local treesit-font-lock-settings
                  (seq-remove (lambda (setting) (eq (nth 2 setting) 'query))
                              bsl-ts--font-lock-settings)))
    (setq-local treesit-defun-type-regexp
                (rx bos (or "procedure" "function") "_definition" eos)
                treesit-defun-name-function #'bsl-ts--node-name
                treesit-simple-imenu-settings
                '(("Процедуры" "\\`procedure_definition\\'" nil nil)
                  ("Функции" "\\`function_definition\\'" nil nil)
                  ("Области" "\\`preprocessor\\'" bsl-ts--region-p
                   bsl-ts--node-name)))
    (treesit-major-mode-setup)
    ;; `treesit-major-mode-setup' must not replace the text-based indentation.
    (setq-local indent-line-function #'bsl-ts-indent-line)))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.\\(?:bsl\\|os\\)\\'" . bsl-ts-mode))

(provide 'bsl-ts-mode)
;;; bsl-ts-mode.el ends here
