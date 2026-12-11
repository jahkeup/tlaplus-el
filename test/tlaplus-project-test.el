;;; tlaplus-project-test.el --- Tests for tlaplus-project  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-project)

(defmacro tlaplus-project-test-with-project (root &rest body)
  "Run BODY with ROOT bound to a fresh sample project.
The project holds the Counter fixtures under specs/, a model without a
spec and an annotated implementation file under src/."
  (declare (indent 1) (debug t))
  `(tlaplus-test-with-temp-dir ,root
     (make-directory (expand-file-name "specs" ,root))
     (make-directory (expand-file-name "src" ,root))
     (dolist (f '("Counter.tla" "Counter.cfg" "Small.tla" "Broken.cfg"))
       (copy-file (tlaplus-test-fixture f) (expand-file-name (concat "specs/" f) ,root)))
     (write-region "INIT Init\n" nil (expand-file-name "lonely.cfg" ,root))
     (write-region "// counter.go\n// tlaplus-model: ../specs/Counter.cfg#Bounded\npackage counter\n"
                   nil (expand-file-name "src/counter.go" ,root))
     (write-region "package other\n" nil (expand-file-name "src/other.go" ,root))
     (let ((project-find-functions (list (lambda (_) (cons 'transient ,root))))
           (tlaplus-models nil)
           (tlaplus-associated-models nil))
       ,@body)))

(defun tlaplus-project-test--names (models)
  "Return the names of MODELS."
  (mapcar #'tlaplus-model-name models))

(defmacro tlaplus-project-test-in-file (file &rest body)
  "Visit FILE, run BODY there and kill the buffer."
  (declare (indent 1) (debug t))
  `(let ((buf (find-file-noselect ,file)))
     (unwind-protect (with-current-buffer buf ,@body)
       (kill-buffer buf))))

(ert-deftest tlaplus-project-test-discovery ()
  (tlaplus-project-test-with-project root
    (let ((models (tlaplus-project-models root)))
      (should (equal (tlaplus-project-test--names models)
                     '("specs/Broken" "specs/Counter")))
      (should (equal (tlaplus-model-spec (car models))
                     (expand-file-name "specs/Small.tla" root))))))

(ert-deftest tlaplus-project-test-explicit-models ()
  (tlaplus-project-test-with-project root
    (let ((tlaplus-models '("specs/Counter.cfg"
                            (:name "deadlock" :spec "specs/Counter.tla"
                             :config "specs/Counter.cfg" :args ("-deadlock"))
                            (:name "impl" :command "make test" :directory "src"))))
      (let ((models (tlaplus-project-models root)))
        (should (equal (tlaplus-project-test--names models)
                       '("specs/Counter" "deadlock" "impl")))
        (should (equal (tlaplus-model-arguments (nth 1 models)) '("-deadlock")))
        (should (equal (tlaplus-model-directory (nth 2 models))
                       (expand-file-name "src" root)))))))

(ert-deftest tlaplus-project-test-annotations ()
  (tlaplus-project-test-with-project root
    (tlaplus-project-test-in-file (expand-file-name "src/counter.go" root)
      (should (equal (tlaplus-buffer-annotations) '("../specs/Counter.cfg#Bounded")))
      (pcase-let ((`(,models . ,desc) (tlaplus-models-for-buffer)))
        (should (equal desc "associated models"))
        (should (equal (tlaplus-project-test--names models) '("specs/Counter#Bounded")))
        (let ((cfg (tlaplus-cfg-sections (tlaplus-model-config (car models)))))
          (should (equal (tlaplus-cfg-assertions
                          (tlaplus-model-config (car models)))
                         '((invariant . "Bounded"))))
          (should (assq 'specification cfg)))))))

(ert-deftest tlaplus-project-test-associated-by-name ()
  (tlaplus-project-test-with-project root
    (tlaplus-project-test-in-file (expand-file-name "src/other.go" root)
      (let ((tlaplus-associated-models '("specs/Broken")))
        (should (equal (tlaplus-project-test--names (car (tlaplus-models-for-buffer)))
                       '("specs/Broken")))))))

(ert-deftest tlaplus-project-test-dwim-fallbacks ()
  (tlaplus-project-test-with-project root
    ;; Unwired implementation code runs the whole suite.
    (tlaplus-project-test-in-file (expand-file-name "src/other.go" root)
      (pcase-let ((`(,models . ,desc) (tlaplus-models-for-buffer)))
        (should (equal desc "TLA+ suite"))
        (should (= (length models) 2))))
    ;; A spec runs its own models...
    (tlaplus-project-test-in-file (expand-file-name "specs/Counter.tla" root)
      (should (equal (tlaplus-project-test--names (car (tlaplus-models-for-buffer)))
                     '("specs/Counter"))))
    ;; ...including models of specs extending it, when it has none.
    (delete-file (expand-file-name "specs/Counter.cfg" root))
    (tlaplus-project-test-in-file (expand-file-name "specs/Counter.tla" root)
      (should (equal (tlaplus-project-test--names (car (tlaplus-models-for-buffer)))
                     '("specs/Broken"))))
    ;; A model runs itself.
    (tlaplus-project-test-in-file (expand-file-name "specs/Broken.cfg" root)
      (should (eq major-mode 'tlaplus-cfg-mode))
      (should (equal (tlaplus-project-test--names (car (tlaplus-models-for-buffer)))
                     '("specs/Broken"))))))

(ert-deftest tlaplus-project-test-assertion-candidates ()
  (tlaplus-project-test-with-project root
    (let* ((m (tlaplus--model-from-file "specs/Counter.cfg" root))
           (c (tlaplus--assertion-candidates m)))
      (should (equal (seq-take c 2) '("TypeOK" "Bounded")))
      (should (member "Init" c)))))

(ert-deftest tlaplus-project-test-safe-local-values ()
  (should (tlaplus--model-entries-safe-p '("a.cfg" (:spec "a.tla" :config "a.cfg"))))
  (should-not (tlaplus--model-entries-safe-p '((:spec "a.tla" :args ("-dump" "/x")))))
  (should-not (tlaplus--model-entries-safe-p '((:command "rm -rf /"))))
  (should-not (tlaplus--model-entries-safe-p '((:spec (eval . 1)))))
  (should-not (tlaplus--model-entries-safe-p "a.cfg")))

(ert-deftest tlaplus-project-test-dev-mode ()
  (tlaplus-project-test-with-project root
    (tlaplus-project-test-in-file (expand-file-name "src/counter.go" root)
      (tlaplus-dev-mode-maybe)
      (should tlaplus-dev-mode)
      (should (eq (key-binding (kbd "C-c + t")) 'tlaplus-test-dwim)))
    (tlaplus-project-test-in-file (expand-file-name "src/other.go" root)
      (tlaplus-dev-mode-maybe)
      (should-not tlaplus-dev-mode))))

(ert-deftest tlaplus-project-test-real-suite ()
  (skip-unless (tlaplus-test-tools-available-p))
  (tlaplus-project-test-with-project root
    (let ((tlaplus-tlc-arguments '("-workers" "1" "-noGenerateSpecTE"))
          (done nil))
      (tlaplus-project-test-in-file (expand-file-name "src/counter.go" root)
        (let ((tlaplus-run-finished-functions (list (lambda (rs) (setq done rs)))))
          (tlaplus-test-dwim)
          (with-timeout (120 (error "Timed out"))
            (while (not done) (accept-process-output nil 0.1)))
          (should (equal (mapcar #'tlaplus-result-status done) '(pass)))
          (setq done nil)
          (tlaplus-run-suite)
          (with-timeout (120 (error "Timed out"))
            (while (not done) (accept-process-output nil 0.1)))
          (should (equal (mapcar #'tlaplus-result-status done) '(fail pass)))
          (should (equal (tlaplus-result-message (car done))
                         "Invariant Small is violated."))
          ;; Each model announces its directory for `next-error'.
          (with-current-buffer tlaplus-tlc-buffer-name
            (should (string-search
                     (format "Entering directory '%s'"
                             (file-name-as-directory (expand-file-name "specs" root)))
                     (buffer-string))))))
      (kill-buffer tlaplus-tlc-buffer-name))))

(provide 'tlaplus-project-test)
;;; tlaplus-project-test.el ends here
