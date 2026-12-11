;;; tlaplus-pcal-test.el --- Tests for tlaplus-pcal  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-mode)
(require 'tlaplus-pcal)

(ert-deftest tlaplus-pcal-test-parse-error ()
  (should (equal (tlaplus-pcal-parse-error
                  "pcal.trans Version 1.11\n\nUnrecoverable error:\n -- Missing label at the following location:\n     line 13, column 13.\n")
                 '("Missing label at the following location:" 13 13)))
  (should (equal (tlaplus-pcal-parse-error
                  "Unrecoverable error:\n -- Empty right-hand side of assignment at \n    line 4, column 5.\n")
                 '("Empty right-hand side of assignment at" 4 5)))
  (should (equal (car (tlaplus-pcal-parse-error
                       "Unrecoverable error:\n -- Beginning of algorithm string --algorithm not found.\n"))
                 "Beginning of algorithm string --algorithm not found."))
  (should-not (tlaplus-pcal-parse-error "Translation completed.\n")))

(ert-deftest tlaplus-pcal-test-command ()
  (let ((tlaplus-tools-jar nil) (tlaplus-use-nix nil)
        (tlaplus-pcal-arguments '("-termination")))
    (cl-letf (((symbol-function 'executable-find) (lambda (p &rest _) p)))
      (should (equal (tlaplus-pcal-command "/x/Algo.tla")
                     '("pcal" "-nocfg" "-termination" "Algo.tla")))
      (let ((tlaplus-pcal-write-cfg t))
        (should (equal (tlaplus-pcal-command "/x/Algo.tla")
                       '("pcal" "-termination" "Algo.tla")))))))

(ert-deftest tlaplus-pcal-test-real-translation ()
  (skip-unless (tlaplus-test-tools-available-p))
  (tlaplus-test-with-temp-dir dir
    (let ((file (expand-file-name "Euclid.tla" dir)))
      (copy-file (tlaplus-test-fixture "Euclid.tla") file)
      (let ((buf (find-file-noselect file)))
        (unwind-protect
            (with-current-buffer buf
              (search-forward "Loop:")
              (tlaplus-pcal-translate)
              (should (looking-back "Loop:" (line-beginning-position)))
              (should (string-match-p "^Next == " (buffer-string)))
              (should-not (file-exists-p (expand-file-name "Euclid.old" dir)))
              (should-not (file-exists-p (expand-file-name "Euclid.cfg" dir)))
              ;; Introduce an error and check point moves to it.
              (goto-char (point-min))
              (search-forward "u := u - v;")
              (replace-match "u := ;")
              (goto-char (point-min))
              (should-error (tlaplus-pcal-translate) :type 'user-error)
              (should (= (line-number-at-pos) 13)))
          (with-current-buffer buf (set-buffer-modified-p nil))
          (kill-buffer buf))))))

(provide 'tlaplus-pcal-test)
;;; tlaplus-pcal-test.el ends here
