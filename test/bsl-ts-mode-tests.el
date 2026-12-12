;;; bsl-ts-mode-tests.el --- Tests for bsl-ts-mode  -*- lexical-binding: t; -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Code:

(require 'ert)
(require 'bsl-ts-mode)

(defconst bsl-ts-tests--module "\
#Область ПрограммныйИнтерфейс

&НаСервере
Асинх Функция Остаток(Знач Товар,
	Склад = Неопределено) Экспорт
	// комментарий
	Запрос = Новый Запрос;
	Запрос.Текст =
	\"ВЫБРАТЬ ПЕРВЫЕ 1
	|	СУММА(Т.Количество) КАК Количество
	|ИЗ
	|	РегистрНакопления.Остатки КАК Т
	|ГДЕ
	|	Т.Товар = &Товар И Т.Ссылка = &Ссылка\";
	ЕСЛИ Товар = 1
		И Склад = 2 Тогда
		Для Каждого Строка Из Таблица Цикл
			Сообщить(Строка.Если);
		КонецЦикла;
	ИначеЕсли Склад = 3 Тогда Возврат 0;
	Иначе
		Попытка
			Выполнить(\"А = 1;\");
		Исключение
			ВызватьИсключение;
		КонецПопытки;
	КонецЕсли;
	Если Истина Тогда Возврат 1; КонецЕсли;
	Возврат \"ВЫБРАТЬСЯ\";
КонецФункции

#КонецОбласти

Procedure Test()
	While True Do
		Break;
	EndDo;
EndProcedure
")

(defmacro bsl-ts-tests--with (text &rest body)
  "Run BODY in a `bsl-ts-mode' buffer holding TEXT."
  (declare (indent 1))
  `(with-temp-buffer
     (insert ,text)
     (bsl-ts-mode)
     (goto-char (point-min))
     ,@body))

(defun bsl-ts-tests--face (text)
  "Return the face at the start of the next occurrence of TEXT."
  (let ((case-fold-search nil))
    (search-forward text))
  (get-text-property (match-beginning 0) 'face))

(ert-deftest bsl-ts-test-grammars ()
  (should (treesit-ready-p 'bsl t))
  (should (treesit-ready-p 'sdbl-embedded t)))

(ert-deftest bsl-ts-test-indent-region ()
  "Indentation is restored after all of it is removed."
  (bsl-ts-tests--with bsl-ts-tests--module
    (while (not (eobp))
      (delete-horizontal-space)
      (forward-line 1))
    (let ((inhibit-message t))
      (indent-region (point-min) (point-max)))
    (should (equal (buffer-string) bsl-ts-tests--module))))

(ert-deftest bsl-ts-test-indent-typing ()
  "Lines are indented while the surrounding code is still incomplete."
  (bsl-ts-tests--with ""
    (electric-indent-local-mode 1)
    (seq-doseq (char "Процедура А()\nЕсли Б Тогда\nВ = 1;\nИначе\nВ = 2;\nКонецЕсли;")
      (let ((last-command-event char))
        (if (eq char ?\n)
            (call-interactively #'newline)
          (call-interactively #'self-insert-command))))
    (should (equal (buffer-string) "\
Процедура А()
	Если Б Тогда
		В = 1;
	Иначе
		В = 2;
	КонецЕсли;"))))

(ert-deftest bsl-ts-test-font-lock ()
  (bsl-ts-tests--with bsl-ts-tests--module
    (font-lock-ensure)
    (should (eq (bsl-ts-tests--face "#Область") 'font-lock-preprocessor-face))
    (should (eq (bsl-ts-tests--face "&НаСервере") 'font-lock-preprocessor-face))
    (should (eq (bsl-ts-tests--face "Остаток") 'font-lock-function-name-face))
    (should (eq (bsl-ts-tests--face "// комм") 'font-lock-comment-face))
    (should (eq (bsl-ts-tests--face "ЕСЛИ") 'font-lock-keyword-face))
    (should (eq (bsl-ts-tests--face "И Склад") 'font-lock-keyword-face))
    (should (eq (bsl-ts-tests--face "Выполнить") 'font-lock-keyword-face))
    ;; Starts like a query, but is an ordinary string.
    (should (eq (bsl-ts-tests--face "ВЫБРАТЬСЯ") 'font-lock-string-face))))

(ert-deftest bsl-ts-test-font-lock-query ()
  (bsl-ts-tests--with bsl-ts-tests--module
    (font-lock-ensure)
    (should (eq (bsl-ts-tests--face "ВЫБРАТЬ") 'font-lock-keyword-face))
    (should (eq (bsl-ts-tests--face "СУММА") 'font-lock-builtin-face))
    (should (eq (bsl-ts-tests--face "(") 'default))
    (should (eq (bsl-ts-tests--face ")") 'default))
    (should (eq (bsl-ts-tests--face "&Товар") 'font-lock-variable-name-face))
    (should (eq (bsl-ts-tests--face "&Ссылка") 'font-lock-variable-name-face))))

(ert-deftest bsl-ts-test-without-query-grammar ()
  "The mode works when only the main grammar is installed."
  (cl-letf* ((ready (symbol-function 'treesit-ready-p))
             ((symbol-function 'treesit-ready-p)
              (lambda (language &optional quiet)
                (and (eq language 'bsl) (funcall ready language quiet)))))
    (bsl-ts-tests--with bsl-ts-tests--module
      (font-lock-ensure)
      (should (eq (bsl-ts-tests--face "Функция") 'font-lock-keyword-face))
      (should (eq (bsl-ts-tests--face "ВЫБРАТЬ") 'font-lock-string-face)))))

(ert-deftest bsl-ts-test-navigation ()
  (bsl-ts-tests--with bsl-ts-tests--module
    (let ((index (funcall imenu-create-index-function)))
      (should (assoc "Остаток" (cdr (assoc "Функции" index))))
      (should (assoc "Test" (cdr (assoc "Процедуры" index))))
      (should (assoc "ПрограммныйИнтерфейс" (cdr (assoc "Области" index)))))
    (search-forward "Break")
    (beginning-of-defun)
    (should (looking-at-p "Procedure Test"))))

(ert-deftest bsl-ts-test-lsp-contact ()
  (let ((bsl-ts-lsp-command '("server" "--lsp")))
    (let ((bsl-ts-lsp-max-heap "1g"))
      (should (equal (bsl-ts-lsp-contact)
                     '("env" "_JAVA_OPTIONS=-Xmx1g" "server" "--lsp"))))
    (let ((bsl-ts-lsp-max-heap nil))
      (should (equal (bsl-ts-lsp-contact) '("server" "--lsp"))))))

(ert-deftest bsl-ts-test-auto-mode ()
  (dolist (file '("Module.bsl" "script.os"))
    (should (eq (assoc-default file auto-mode-alist #'string-match)
                'bsl-ts-mode))))

(provide 'bsl-ts-mode-tests)
;;; bsl-ts-mode-tests.el ends here
