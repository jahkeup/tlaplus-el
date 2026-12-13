;;; tlaplus-core-test.el --- Tests for tlaplus-core  -*- lexical-binding: t; -*-

;;; Code:

(require 'tlaplus-test-helper)
(require 'tlaplus-core)

(ert-deftest tlaplus-core-test-jar-takes-precedence ()
  (tlaplus-test-with-temp-dir dir
    (let* ((jar (expand-file-name "tla2tools.jar" dir))
           (tlaplus-tools-jar jar)
           (tlaplus-java-program "java")
           (tlaplus-java-options '("-Xss4m")))
      (write-region "" nil jar)
      (should (equal (tlaplus-tool-command 'tlc "-workers" "1" "Spec")
                     `("java" "-Xss4m" "-cp" ,jar "tlc2.TLC"
                       "-workers" "1" "Spec")))
      (should (equal (last (tlaplus-tool-command 'sany) 1)
                     '("tla2sany.SANY"))))))

(ert-deftest tlaplus-core-test-relative-jar-uses-project-root ()
  (tlaplus-test-with-temp-dir dir
    (make-directory (expand-file-name "lib" dir))
    (make-directory (expand-file-name "specs" dir))
    (write-region "" nil (expand-file-name "lib/tools.jar" dir))
    (let ((project-find-functions (list (lambda (_) (cons 'transient dir))))
          (default-directory (expand-file-name "specs/" dir))
          (tlaplus-tools-jar "lib/tools.jar")
          (tlaplus-use-nix nil))
      (should (member (expand-file-name "lib/tools.jar" dir)
                      (tlaplus-tool-command 'sany))))))

(ert-deftest tlaplus-core-test-missing-jar-signals ()
  (let ((tlaplus-tools-jar "/nonexistent/tla2tools.jar"))
    (should-error (tlaplus-tool-command 'tlc) :type 'tlaplus-tool-missing)))

(ert-deftest tlaplus-core-test-installed-program ()
  (tlaplus-test-with-temp-dir dir
    (let ((exec-path (list dir))
          (tlaplus-tools-jar nil)
          (tlaplus-use-nix nil)
          (prog (expand-file-name "tlasany" dir)))
      (write-region "#!/bin/sh\n" nil prog)
      (set-file-modes prog #o755)
      (should (equal (tlaplus-tool-command 'sany "X.tla") '("tlasany" "X.tla")))
      (should (tlaplus-tool-available-p 'sany))
      (should-not (tlaplus-tool-available-p 'tlc)))))

(ert-deftest tlaplus-core-test-nix-fallback ()
  (tlaplus-test-with-temp-dir dir
    (let ((exec-path (list dir))
          (tlaplus-tools-jar nil)
          (tlaplus-nix-installable ".#tlaplus")
          (nix (expand-file-name "nix" dir)))
      (write-region "#!/bin/sh\n" nil nix)
      (set-file-modes nix #o755)
      (let ((tlaplus-use-nix 'auto))
        (should (equal (tlaplus-tool-command 'tlc "M")
                       '("nix" "--extra-experimental-features" "nix-command flakes"
                         "shell" ".#tlaplus" "--command" "tlc" "M"))))
      (let ((tlaplus-use-nix nil))
        (should-error (tlaplus-tool-command 'tlc) :type 'tlaplus-tool-missing)))))

(ert-deftest tlaplus-core-test-nix-is-opt-in ()
  (should-not (default-value 'tlaplus-use-nix))
  (tlaplus-test-with-temp-dir dir
    (let ((exec-path (list dir)) (tlaplus-tools-jar nil))
      (write-region "#!/bin/sh\n" nil (expand-file-name "nix" dir))
      (set-file-modes (expand-file-name "nix" dir) #o755)
      ;; Nix is installed, but nothing is fetched unless asked for.
      (should-error (tlaplus-tool-command 'tlc) :type 'tlaplus-tool-missing))))

(ert-deftest tlaplus-core-test-nix-develop ()
  (tlaplus-test-with-temp-dir dir
    (let ((exec-path (list dir))
          (tlaplus-tools-jar nil)
          (tlaplus-use-nix 'auto)
          (tlaplus-nix-subcommand 'develop)
          (tlaplus-nix-installable ".")
          (tlaplus-nix-tool-installables '((everystate . ".#everystate"))))
      (write-region "#!/bin/sh\n" nil (expand-file-name "nix" dir))
      (set-file-modes (expand-file-name "nix" dir) #o755)
      (should (equal (tlaplus-tool-command 'tlc "M")
                     '("nix" "--extra-experimental-features" "nix-command flakes"
                       "develop" "." "--command" "tlc" "M")))
      ;; A dev shell provides the other tools too...
      (should (equal (nthcdr 3 (tlaplus-tool-command 'apalache))
                     '("develop" "." "--command" "apalache-mc")))
      ;; ...unless they have their own package.
      (should (equal (nthcdr 3 (tlaplus-tool-command 'everystate))
                     '("shell" ".#everystate" "--command" "everystate"))))))

(ert-deftest tlaplus-core-test-nix-always ()
  (tlaplus-test-with-temp-dir dir
    (let ((exec-path (list dir))
          (tlaplus-tools-jar "/also/ignored.jar")
          (tlaplus-use-nix t))
      (dolist (p '("nix" "tlc"))
        (write-region "" nil (expand-file-name p dir))
        (set-file-modes (expand-file-name p dir) #o755))
      (should (equal (seq-take (tlaplus-tool-command 'tlc) 1) '("nix"))))))

(ert-deftest tlaplus-core-test-unknown-tool ()
  (should-error (tlaplus-tool-command 'nope)))

(ert-deftest tlaplus-core-test-library-environment ()
  (tlaplus-test-with-temp-dir dir
    (let ((default-directory dir)
          (tlaplus-library-path '("modules" "/abs/lib"))
          (process-environment '("JAVA_TOOL_OPTIONS=-Xmx1g" "HOME=/h")))
      (let ((env (tlaplus-process-environment dir '("/extra"))))
        (should (equal (car env)
                       (concat "JAVA_TOOL_OPTIONS=-Xmx1g -DTLA-Library="
                               (string-join
                                (list "/extra"
                                      (expand-file-name "modules" dir)
                                      "/abs/lib")
                                path-separator))))))
    (let ((tlaplus-library-path nil)
          (process-environment '("A=1")))
      (should (equal (tlaplus-process-environment dir) '("A=1"))))))

(ert-deftest tlaplus-core-test-tool-locations-are-not-safe-locals ()
  ;; A repository must not be able to choose which programs run.
  (should-not (safe-local-variable-p 'tlaplus-tools-jar "tools/evil.jar"))
  (should-not (safe-local-variable-p 'tlaplus-nix-installable "github:evil/x#pwn"))
  (should-not (safe-local-variable-p 'tlaplus-use-nix t))
  ;; Nix fetches and runs code: off by default, and only off is safe.
  (should-not (safe-local-variable-p 'tlaplus-use-nix 'auto))
  (should (safe-local-variable-p 'tlaplus-use-nix nil))
  (should-not (safe-local-variable-p 'tlaplus-nix-subcommand 'develop))
  (should (safe-local-variable-p 'tlaplus-library-path '("specs/modules"))))

(ert-deftest tlaplus-core-test-class-from-wrapper ()
  ;; nixpkgs installs no wrapper for tla2tex.TeX; its class runs with the
  ;; Java and jar of the wrappers it does install.
  (tlaplus-test-with-temp-dir dir
    (let ((jar (expand-file-name "tla2tools.jar" dir))
          (wrapper (expand-file-name "tlc" dir)))
      (write-region "" nil jar)
      (write-region (format "#! /bin/bash -e\nexec \"/opt/jdk/bin/java\"  -XX:+UseParallelGC -cp %s tlc2.TLC \"$@\" \n" jar)
                    nil wrapper)
      (set-file-modes wrapper #o755)
      (let ((exec-path (list dir)) (tlaplus-tools-jar nil) (tlaplus-use-nix nil))
        (should (equal (tlaplus-tool-command 'tex-embed "doc.tex")
                       (list "/opt/jdk/bin/java" "-XX:+UseParallelGC" "-cp" jar
                             "tla2tex.TeX" "doc.tex")))
        ;; Without any wrapper there is no way to run it.
        (delete-file wrapper)
        (should-error (tlaplus-tool-command 'tex-embed) :type 'tlaplus-tool-missing)))))

(ert-deftest tlaplus-core-test-buffer-local-environment-is-carried ()
  ;; envrc and buffer-env make these buffer-local; `with-temp-buffer'
  ;; alone would see the global values.
  (with-temp-buffer
    (setq-local process-environment (cons "TLAPLUS_TEST_ENV=local" process-environment))
    (setq-local exec-path (cons "/tlaplus-test/bin" exec-path))
    (setq-local tlaplus-library-path '("modules"))
    (should (equal (tlaplus--with-temp-buffer
                     (list (getenv "TLAPLUS_TEST_ENV") (car exec-path)))
                   '("local" "/tlaplus-test/bin")))
    (let ((settings (tlaplus--local-settings)))
      (should (equal (alist-get 'tlaplus-library-path settings) '("modules")))
      (should (assq 'exec-path settings))
      ;; Internal and unrelated variables are not carried.
      (should-not (assq 'major-mode settings))
      (with-temp-buffer
        (tlaplus--apply-settings settings)
        (should (local-variable-p 'tlaplus-library-path))
        (should (equal (getenv "TLAPLUS_TEST_ENV") "local"))))))

(provide 'tlaplus-core-test)
;;; tlaplus-core-test.el ends here
