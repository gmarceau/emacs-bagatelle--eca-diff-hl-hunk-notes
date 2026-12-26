;;; bagatelle--eca-diff-hl-hunk-notes-test.el --- Tests for bagatelle--eca-diff-hl-hunk-notes.el -*- lexical-binding: t -*-

;; Copyright (C) 2026 Guillaume Marceau

;; This file is not part of GNU Emacs.

;; This program is free software: you can redistribute it and/or modify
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

;; Run from the repository root:
;;
;;   emacs -Q --batch -l bagatelle--eca-diff-hl-hunk-notes-test.el -f ert-run-tests-batch-and-exit
;;
;; diff-hl, magit and hunk-notes come from your installed packages
;; (`package-initialize'); the ECA tests are skipped when eca is not
;; installed.  Each test works in its own temporary git repository;
;; nothing is sent to an agent.  The expected storage keys are
;; computed with plain `git rev-parse', not with the code under test.

;;; Code:

(require 'ert)
(require 'cl-lib)
(package-initialize)
(add-to-list 'load-path (file-name-directory (or load-file-name
                                                 buffer-file-name)))
(require 'bagatelle--eca-diff-hl-hunk-notes)
(require 'magit)
(require 'hunk-notes)

;; eca loads only in the tests that use it; declare what they touch,
;; so `eca--sessions' is let-bound dynamically there.
(defvar eca--sessions)
(defvar eca--session-id-cache)
(declare-function eca-session "eca-util")
(declare-function eca-assoc "eca-util")
(declare-function make-eca--session "eca-util")

;;;; Helpers

(defvar gm/bagatelle-review-test-root nil
  "Root of the temporary repository the current test is running in.")

(defvar gm/bagatelle-review-test-status-files
  '(("seed.txt" . "seed\n")
    ("d.txt" . "d 1\nd 2\nd 3\nd 4\nd 5\nd 6\nd 7\nd 8\n")))

(defmacro gm/bagatelle-review-test-with-repo (files &rest body)
  "Run BODY in a temporary git repository seeded with FILES.
FILES is a list of (NAME . CONTENT), all committed as \"commit-one\".
Skip the test unless git, magit and hunk-notes are available.  Kill
the buffers BODY creates and delete the repository afterwards."
  (declare (indent 1))
  `(progn
     (skip-unless (executable-find "git"))
     (skip-unless (locate-library "magit"))
     (skip-unless (locate-library "hunk-notes"))
     (let ((gm/bagatelle-review-test-root (file-name-as-directory
                              (make-temp-file "review-test-repo-" t)))
           ;; Comments are saved as they are added: keep them out of
           ;; the real ~/.emacs.d/hunk-notes/reviews/.
           (hunk-notes-storage-directory
            (file-name-as-directory
             (make-temp-file "review-test-store-" t))))
       (let ((previous-buffers (buffer-list)))
         (unwind-protect
             (let ((default-directory gm/bagatelle-review-test-root))
               (dolist (file ,files)
                 (gm/bagatelle-review-test-write (car file) (cdr file)))
               (gm/bagatelle-review-test-git "init" "--quiet" "-b" "main")
               (gm/bagatelle-review-test-git "config" "user.name" "review-test")
               (gm/bagatelle-review-test-git "config" "user.email" "review-test@example.com")
               (gm/bagatelle-review-test-git "add" ".")
               (gm/bagatelle-review-test-git "commit" "--quiet" "-m" "commit-one")
               ,@body)
           (dolist (buffer (buffer-list))
             (unless (memq buffer previous-buffers)
               (with-current-buffer buffer (set-buffer-modified-p nil))
               (ignore-errors (kill-buffer buffer))))
           (delete-directory gm/bagatelle-review-test-root t)
           (delete-directory hunk-notes-storage-directory t))))))

(defun gm/bagatelle-review-test-write (name content)
  "Write CONTENT to NAME in the test repository."
  (let ((file (expand-file-name name gm/bagatelle-review-test-root)))
    (when (file-name-directory file)
      (make-directory (file-name-directory file) t))
    (write-region content nil file nil 'silent)))

(defun gm/bagatelle-review-test-git (&rest args)
  "Run git ARGS in the test repository."
  (let ((default-directory gm/bagatelle-review-test-root))
    (unless (eq 0 (apply #'process-file "git" nil nil nil args))
      (error "git %s failed" args))))

(defun gm/bagatelle-review-test-rev-parse (rev)
  "Return the full sha git gives for REV in the test repository.
This is what `gm/bagatelle-review-canonical-rev' must produce; computed
independently of the code under test."
  (with-temp-buffer
    (let ((default-directory gm/bagatelle-review-test-root))
      (process-file "git" nil t nil "rev-parse" rev)
      (string-trim (buffer-string)))))

(defun gm/bagatelle-review-test-review-buffers ()
  "The review buffers hunk-notes review commands have created."
  (seq-filter (lambda (buffer)
                (string-prefix-p "*hunk-notes" (buffer-name buffer)))
              (buffer-list)))

(defun gm/bagatelle-review-test-error-message (thunk)
  "Call THUNK; return the message of the user-error it signals.
Fail the surrounding test when THUNK does not signal one."
  (car (cdr (should-error (funcall thunk) :type 'user-error))))

(defun gm/bagatelle-review-test-magit-status ()
  "Open a magit-status buffer on the test repository."
  (magit-status-setup-buffer gm/bagatelle-review-test-root))

(defun gm/bagatelle-review-test-lines (changed)
  "Return fifteen lines \"line N\", with the lines in CHANGED marked.
Two marks on opposite ends of the file give `git diff' two distinct
hunks (with the default three lines of context they would merge)."
  (mapconcat (lambda (index)
               (if (memq index changed)
                   (format "line %d changed" index)
                 (format "line %d" index)))
             (number-sequence 1 15) "\n"))

(defun gm/bagatelle-review-test-status-fixture ()
  "Finish the status fixture: empty commit, staged, unstaged, untracked."
  ;; Nothing is staged yet, so --allow-empty really commits nothing.
  (gm/bagatelle-review-test-git "commit" "--quiet" "--allow-empty" "-m" "commit-two")
  (gm/bagatelle-review-test-write "s.txt" "staged line one\nstaged line two\n")
  (gm/bagatelle-review-test-git "add" "s.txt")
  (gm/bagatelle-review-test-write "d.txt" "d 1\nd 2 changed\nd 3\nd 4\nd 5\nd 6\nd 7\nd 8\n")
  (gm/bagatelle-review-test-write "untracked.txt" "untracked content\n"))

;;;; gm/bagatelle-review-file-since-head

(ert-deftest gm/bagatelle-review-file-since-head/reviews-with-full-two-hunk-diff ()
  (gm/bagatelle-review-test-with-repo
      (list (cons "file.txt" (gm/bagatelle-review-test-lines nil)))
    (gm/bagatelle-review-test-write "file.txt" (gm/bagatelle-review-test-lines '(3 12)))
    (let ((review (gm/bagatelle-review-file-since-head "file.txt")))
      (should (eq review (get-buffer "*hunk-notes git HEAD -- file.txt*")))
      (with-current-buffer review
        (should (equal hunk-notes-diff-id "git-file:file.txt"))
        (should (equal hunk-notes-base-revision "HEAD"))
        (should (equal hunk-notes-target-revision "working-copy"))
        (should (equal hunk-notes-repo-root gm/bagatelle-review-test-root))
        (should hunk-notes-mode)
        ;; The whole diff, not just its first line: both hunks and both
        ;; changed lines (the first-line-only truncation would leave the
        ;; buffer without any @@ header at all).
        (should (equal (how-many "^@@" (point-min) (point-max)) 2))
        (should (string-search "line 3 changed" (buffer-string)))
        (should (string-search "line 12 changed" (buffer-string)))))))

(ert-deftest gm/bagatelle-review-file-since-head/no-changes-errors-leaves-no-buffer ()
  (gm/bagatelle-review-test-with-repo
      (list (cons "file.txt" (gm/bagatelle-review-test-lines '(3 12)))
            (cons "calm.txt" (gm/bagatelle-review-test-lines '(0))))
    (should (equal (gm/bagatelle-review-test-error-message
                    (lambda () (gm/bagatelle-review-file-since-head "calm.txt")))
                   "No changes to calm.txt since HEAD"))
    (should (null (gm/bagatelle-review-test-review-buffers)))))

;;;; Unstaged / staged / last-commit diffs from magit-status

(defun gm/bagatelle-review-test-status-goto (file-re line-re)
  "In the current magit-status buffer, go to LINE-RE inside FILE-RE.
Expand the file section first so its hunks are visible; LINE-RE nil
leaves point on the file line."
  (goto-char (point-min))
  (re-search-forward file-re)
  (beginning-of-line)
  (magit-section-show (magit-current-section))
  (when line-re
    (re-search-forward line-re)
    (beginning-of-line)))

(defun gm/bagatelle-review-test-current-line (buffer)
  "The line at BUFFER's point."
  (with-current-buffer buffer
    (buffer-substring-no-properties (pos-bol) (pos-eol))))

(ert-deftest gm/bagatelle-review-unstaged/opens-on-the-magit-line ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let* ((status (gm/bagatelle-review-test-magit-status))
           (review (with-current-buffer status
                     (gm/bagatelle-review-test-status-goto "^modified\\s-+d.txt$"
                                              "^\\+d 2 changed$")
                     (gm/bagatelle-review-unstaged))))
      (should (equal (buffer-name review) "*hunk-notes git unstaged*"))
      (with-current-buffer review
        (should hunk-notes-mode)
        (should (equal hunk-notes-diff-id "git-unstaged"))
        ;; Plain `git diff': the staged s.txt is not in it.
        (should-not (string-search "s.txt" (buffer-string))))
      (should (equal (gm/bagatelle-review-test-current-line review) "+d 2 changed")))))

(ert-deftest gm/bagatelle-review-staged/opens-on-the-magit-line ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let* ((status (gm/bagatelle-review-test-magit-status))
           (review (with-current-buffer status
                     (gm/bagatelle-review-test-status-goto "^new file\\s-+s.txt$"
                                              "^\\+staged line two$")
                     (gm/bagatelle-review-staged))))
      (should (equal (buffer-name review) "*hunk-notes git staged*"))
      (with-current-buffer review
        (should (equal hunk-notes-diff-id "git-staged"))
        (should-not (string-search "d 2 changed" (buffer-string))))
      (should (equal (gm/bagatelle-review-test-current-line review) "+staged line two")))))

(ert-deftest gm/bagatelle-review-staged/file-line-lands-on-file-header ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let* ((status (gm/bagatelle-review-test-magit-status))
           (review (with-current-buffer status
                     (gm/bagatelle-review-test-status-goto "^new file\\s-+s.txt$" nil)
                     (gm/bagatelle-review-staged))))
      (should (equal (gm/bagatelle-review-test-current-line review)
                     "diff --git a/s.txt b/s.txt")))))

(ert-deftest gm/bagatelle-review-working-copy/opens-on-the-magit-line ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let* ((status (gm/bagatelle-review-test-magit-status))
           (review (with-current-buffer status
                     (gm/bagatelle-review-test-status-goto "^new file\\s-+s.txt$"
                                              "^\\+staged line two$")
                     (gm/bagatelle-review-working-copy))))
      (should (equal (buffer-name review) "*hunk-notes git working copy*"))
      (should (equal (gm/bagatelle-review-test-current-line review) "+staged line two")))))

(ert-deftest gm/bagatelle-review-unstaged/file-not-in-diff-stays-at-top ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let* ((status (gm/bagatelle-review-test-magit-status))
           (review (with-current-buffer status
                     (gm/bagatelle-review-test-status-goto "^new file\\s-+s.txt$" nil)
                     (gm/bagatelle-review-unstaged))))
      (should (= (with-current-buffer review (point)) 1)))))

(ert-deftest gm/bagatelle-review-unstaged/from-a-file-buffer-opens-on-its-line ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (with-current-buffer
                      (find-file-noselect (expand-file-name "d.txt" gm/bagatelle-review-test-root))
                    (goto-char (point-min))
                    (forward-line 1)    ; line 2, "d 2 changed"
                    ;; Narrowed: the line still counts from the file's top.
                    (narrow-to-region (pos-bol) (point-max))
                    (gm/bagatelle-review-unstaged))))
      (should (equal (buffer-name review) "*hunk-notes git unstaged*"))
      (should (equal (gm/bagatelle-review-test-current-line review) "+d 2 changed")))))

(ert-deftest gm/bagatelle-review-staged/from-a-plain-buffer-opens-at-top ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (with-temp-buffer
                    (setq default-directory gm/bagatelle-review-test-root)
                    (gm/bagatelle-review-staged))))
      (should (equal (buffer-name review) "*hunk-notes git staged*"))
      (should (= (with-current-buffer review (point)) 1)))))

(ert-deftest gm/bagatelle-review-staged/nothing-staged-errors-leaves-no-buffer ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (let ((status (gm/bagatelle-review-test-magit-status)))
      (with-current-buffer status
        (should (equal (gm/bagatelle-review-test-error-message
                        #'gm/bagatelle-review-staged)
                       "Nothing staged")))
      (should (null (gm/bagatelle-review-test-review-buffers))))))

(ert-deftest gm/bagatelle-review-last-commit/keyed-by-sha-lands-on-line-number ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-write "d.txt" "d 1\nd 2\nd 3\nd 4\nd 5 committed\nd 6\nd 7\nd 8\n")
    (gm/bagatelle-review-test-git "commit" "--quiet" "-am" "commit-two")
    (gm/bagatelle-review-test-write "d.txt" "d 1\nd 2 changed\nd 3\nd 4\nd 5 committed\nd 6\nd 7\nd 8\n")
    (let* ((sha (gm/bagatelle-review-test-rev-parse "HEAD"))
           (status (gm/bagatelle-review-test-magit-status))
           (review (with-current-buffer status
                     (gm/bagatelle-review-test-status-goto "^modified\\s-+d.txt$"
                                              "^\\+d 2 changed$")
                     (gm/bagatelle-review-last-commit))))
      (should (equal (buffer-name review) (format "*hunk-notes git %s*" sha)))
      (with-current-buffer review
        (should (equal hunk-notes-diff-id (format "git-revision:%s" sha))))
      ;; "d 2 changed" is not in the commit; its line 2 is.
      (should (equal (gm/bagatelle-review-test-current-line review) " d 2")))))

(ert-deftest gm/bagatelle-review--diff-position/first-kept-line-at-or-past-line ()
  (with-temp-buffer
    (insert "diff --git a/f b/f\n--- a/f\n+++ b/f\n"
            "@@ -1,3 +1,3 @@\n a\n-old\n+new\n c\n")
    (let ((line-at (lambda (line)
                     (buffer-substring-no-properties
                      (goto-char (gm/bagatelle-review--diff-position "f" line))
                      (pos-eol)))))
      (should (equal (funcall line-at 2) "+new"))
      (should (equal (funcall line-at 3) " c"))
      ;; Past every hunk, or no line: the file header.
      (should (equal (funcall line-at 9) "diff --git a/f b/f"))
      (should (equal (funcall line-at nil) "diff --git a/f b/f")))
    (should (null (gm/bagatelle-review--diff-position "g" 1)))
    ;; With a second file after f, a line past f's hunks still stops at
    ;; f's header rather than running into g.
    (goto-char (point-max))
    (insert "diff --git a/g b/g\n--- a/g\n+++ b/g\n@@ -1 +1 @@\n-x\n+y\n")
    (should (equal (buffer-substring-no-properties
                    (goto-char (gm/bagatelle-review--diff-position "f" 9)) (pos-eol))
                   "diff --git a/f b/f"))
    (should (equal (buffer-substring-no-properties
                    (goto-char (gm/bagatelle-review--diff-position "g" 1)) (pos-eol))
                   "+y"))
    ;; A path with a directory matches on its b/ side.
    (insert "diff --git a/sub/x b/sub/x\n--- a/sub/x\n+++ b/sub/x\n"
            "@@ -1 +1 @@\n-p\n+q\n")
    (should (equal (buffer-substring-no-properties
                    (goto-char (gm/bagatelle-review--diff-position "sub/x" 1)) (pos-eol))
                   "+q"))))

(ert-deftest gm/bagatelle-review-last-commit/empty-head-errors-leaves-no-buffer ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    ;; The status fixture's HEAD, commit-two, is an empty commit.
    (gm/bagatelle-review-test-status-fixture)
    (with-current-buffer (gm/bagatelle-review-test-magit-status)
      (should (equal (gm/bagatelle-review-test-error-message
                      #'gm/bagatelle-review-last-commit)
                     "No changes to review in HEAD")))
    (should (null (gm/bagatelle-review-test-review-buffers)))))

(ert-deftest gm/bagatelle-review-working-copy/clean-tree-errors-leaves-no-buffer ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (should (equal (gm/bagatelle-review-test-error-message
                    #'gm/bagatelle-review-working-copy)
                   "No changes since HEAD"))
    (should (null (gm/bagatelle-review-test-review-buffers)))))

;;;; gm/bagatelle-review-magit-current (C-c , m)

(defun gm/bagatelle-review-test-magit-current-at (file-re line-re)
  "Run the magit review command from magit-status; return its buffer.
Point goes to LINE-RE inside FILE-RE first; with FILE-RE nil, to the
start of the first line matching LINE-RE."
  (with-current-buffer (gm/bagatelle-review-test-magit-status)
    (if file-re
        (gm/bagatelle-review-test-status-goto file-re line-re)
      (goto-char (point-min))
      (re-search-forward line-re)
      (beginning-of-line))
    (gm/bagatelle-review-magit-current)))

(ert-deftest gm/bagatelle-review-magit-current/unstaged-hunk-opens-unstaged-review-on-its-line ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (gm/bagatelle-review-test-magit-current-at
                   "^modified\\s-+d.txt$" "^\\+d 2 changed$")))
      (should (equal (buffer-name review) "*hunk-notes git unstaged*"))
      (with-current-buffer review
        (should hunk-notes-mode)
        (should (equal hunk-notes-diff-id "git-unstaged")))
      (should (equal (gm/bagatelle-review-test-current-line review)
                     "+d 2 changed")))))

(ert-deftest gm/bagatelle-review-magit-current/centers-the-line-it-jumps-to ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let (centered)
      (cl-letf (((symbol-function 'recenter)
                 (lambda (&rest _)
                   (push (list (buffer-name (window-buffer))
                               (gm/bagatelle-review-test-current-line
                                (window-buffer)))
                         centered))))
        (gm/bagatelle-review-test-magit-current-at
         "^modified\\s-+d.txt$" "^\\+d 2 changed$"))
      (should (equal centered
                     '(("*hunk-notes git unstaged*" "+d 2 changed")))))))

(ert-deftest gm/bagatelle-review-magit-current/staged-hunk-opens-staged-review-on-its-line ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (gm/bagatelle-review-test-magit-current-at
                   "^new file\\s-+s.txt$" "^\\+staged line two$")))
      (should (equal (buffer-name review) "*hunk-notes git staged*"))
      (with-current-buffer review
        (should hunk-notes-mode)
        (should (equal hunk-notes-diff-id "git-staged")))
      (should (equal (gm/bagatelle-review-test-current-line review)
                     "+staged line two")))))

(ert-deftest gm/bagatelle-review-magit-current/file-line-opens-on-the-file-header ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (gm/bagatelle-review-test-magit-current-at
                   "^new file\\s-+s.txt$" nil)))
      (should (equal (buffer-name review) "*hunk-notes git staged*"))
      (should (equal (gm/bagatelle-review-test-current-line review)
                     "diff --git a/s.txt b/s.txt")))))

(ert-deftest gm/bagatelle-review-magit-current/section-heading-opens-at-the-top ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (gm/bagatelle-review-test-magit-current-at
                   nil "^Unstaged changes")))
      (should (equal (buffer-name review) "*hunk-notes git unstaged*"))
      (should (= (with-current-buffer review (point)) 1)))))

(ert-deftest gm/bagatelle-review-magit-current/untracked-file-is-a-user-error ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (should (equal (gm/bagatelle-review-test-error-message
                    (lambda ()
                      (gm/bagatelle-review-test-magit-current-at
                       nil "^Untracked files")))
                   "An untracked file has no diff: stage it first, then review it"))
    (should (null (gm/bagatelle-review-test-review-buffers)))))

(ert-deftest gm/bagatelle-review-magit-current/commit-at-point-opens-its-review ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    ;; commit-one is not HEAD: the review is the commit at point, not
    ;; the last commit.
    (let* ((sha (gm/bagatelle-review-test-rev-parse "HEAD~1"))
           (review (gm/bagatelle-review-test-magit-current-at
                    nil "^[0-9a-f]+ commit-one$")))
      (should (equal (buffer-name review) (format "*hunk-notes git %s*" sha)))
      (with-current-buffer review
        (should hunk-notes-mode)
        (should (equal hunk-notes-diff-id (format "git-revision:%s" sha)))))))

(ert-deftest gm/bagatelle-review-magit-current/empty-commit-at-point-is-a-user-error ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (should (string-prefix-p
             "No changes to review in "
             (gm/bagatelle-review-test-error-message
              (lambda ()
                (gm/bagatelle-review-test-magit-current-at
                 nil "^[0-9a-f]+ main commit-two$")))))
    (should (null (gm/bagatelle-review-test-review-buffers)))))

(ert-deftest gm/bagatelle-review-magit-current/nothing-at-point-says-what-it-reviews ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (should (string-prefix-p
             "Nothing to review here"
             (gm/bagatelle-review-test-error-message
              (lambda ()
                (gm/bagatelle-review-test-magit-current-at
                 nil "^Recent commits")))))
    (with-temp-buffer
      (should (string-prefix-p
               "Not in a magit buffer"
               (gm/bagatelle-review-test-error-message
                #'gm/bagatelle-review-magit-current))))))

(ert-deftest gm/bagatelle-review-magit-current/revision-buffer-is-reviewed-in-place ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (let ((sha (gm/bagatelle-review-test-rev-parse "HEAD"))
          (hunk-notes-auto-enable-in-diff-buffers nil))
      (with-current-buffer (magit-revision-setup-buffer "HEAD" nil nil)
        (should-not hunk-notes-mode)
        (goto-char (point-max))
        (let ((point (point)))
          (should (eq (gm/bagatelle-review-magit-current) (current-buffer)))
          (should hunk-notes-mode)
          (should (derived-mode-p 'magit-revision-mode))
          (should (equal hunk-notes-diff-id (format "git-revision:%s" sha)))
          (should (= (point) point))
          ;; A second call leaves the review as it is.
          (should (eq (gm/bagatelle-review-magit-current) (current-buffer)))
          (should (equal hunk-notes-diff-id (format "git-revision:%s" sha))))
        (should (null (gm/bagatelle-review-test-review-buffers)))))))

;;;; Keymap resolution

(ert-deftest gm/bagatelle-review-test-keymaps/entry-map-and-vc-bindings ()
  ;; The entry map is on C-c , (bound when the package loads), and the diff-hl
  ;; reference revision commands are on VC's C-x v prefix.
  ;; keymap-lookup answers prefix keys with an aggregate keymap, so the
  ;; entry map is asserted through the commands behind its keys.
  (should (keymapp (keymap-lookup global-map "C-c ,")))
  (should (eq (keymap-lookup global-map "C-c , o f")
              'gm/bagatelle-review-file-since-head))
  (should (eq (keymap-lookup global-map "C-c , w")
              'gm/bagatelle-review-working-copy))
  (should (eq (keymap-lookup gm/bagatelle-review-entry-map "o f")
              'gm/bagatelle-review-file-since-head))
  (should (eq (keymap-lookup global-map "C-x v r")
              'diff-hl-set-reference-rev-in-project))
  (should (eq (keymap-lookup global-map "C-x v R")
              'diff-hl-set-reference-rev)))

(ert-deftest gm/bagatelle-review-test-keymaps/diff-hl-buffers-stage-on-s-reference-on-r ()
  ;; In a diff-hl buffer, diff-hl's minor-mode C-x v map (stage on s
  ;; and S) merges with VC's prefix map, which carries the reference.
  (with-temp-buffer
    (diff-hl-mode 1)
    (should (eq (key-binding (kbd "C-x v s")) 'diff-hl-stage-dwim))
    (should (eq (key-binding (kbd "C-x v S")) 'diff-hl-stage-dwim))
    (should (eq (key-binding (kbd "C-x v r"))
                'diff-hl-set-reference-rev-in-project))
    (should (eq (key-binding (kbd "C-x v R")) 'diff-hl-set-reference-rev))))

(ert-deftest gm/bagatelle-review-test-keymaps/diff-keys-are-global-and-reach-magit-status ()
  ;; C-c , u / i / h live in the entry map, so they work everywhere;
  ;; magit-status binds no C-c , of its own to shadow them.
  (should (eq (keymap-lookup global-map "C-c , u")
              'gm/bagatelle-review-unstaged))
  (should (eq (keymap-lookup global-map "C-c , i")
              'gm/bagatelle-review-staged))
  (should (eq (keymap-lookup global-map "C-c , h")
              'gm/bagatelle-review-last-commit))
  (should-not (keymap-lookup magit-status-mode-map "C-c ,"))
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (with-current-buffer (gm/bagatelle-review-test-magit-status)
      (should (eq (key-binding (kbd "C-c , u"))
                  'gm/bagatelle-review-unstaged))
      (should-not (key-binding (kbd "C-c , c")))
      (should (eq (key-binding (kbd "C-c , m"))
                  'gm/bagatelle-review-magit-current))
      (should-not (key-binding (kbd "C-c , o m"))))))

(ert-deftest gm/bagatelle-review-test-keymaps/in-a-review-buffer-minor-mode-precedes ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    ;; Something to review: a clean working copy opens no buffer.
    (gm/bagatelle-review-test-status-fixture)
    (let ((review (gm/bagatelle-review-working-copy)))
      (with-current-buffer review
        (should (equal (buffer-name) "*hunk-notes git working copy*"))
        (should (equal hunk-notes-diff-id "git-working-copy"))
        (should hunk-notes-mode)
        ;; hunk-notes' own map wins on the keys it binds — s sends
        ;; rather than reviewing staged changes, hence C-c , i for
        ;; those; the rest of C-c , falls through to the entry map.
        (should (eq (key-binding (kbd "C-c , s"))
                    'hunk-notes-send-prompt-to-agent))
        (should (eq (key-binding (kbd "C-c , i"))
                    'gm/bagatelle-review-staged))
        (should (eq (key-binding (kbd "C-c , c")) 'hunk-notes-comment-dwim))
        (should (eq (key-binding (kbd "C-c , o f"))
                    'gm/bagatelle-review-file-since-head))
        ;; C-c , m reaches the package's command in review buffers, which
        ;; refuses there.
        (should (eq (key-binding (kbd "C-c , m"))
                    'gm/bagatelle-review-magit-current))
        (should-error (gm/bagatelle-review-magit-current)
                      :type 'user-error)))))

;;;; ECA routing

(defmacro gm/bagatelle-review-test-with-eca-sessions (bindings &rest body)
  "Run BODY with fake ECA sessions as the only running ones.
BINDINGS is a list of (VAR ID FOLDER...): each VAR is bound to a
session with ID owning FOLDERs.  Nothing talks to an ECA server."
  (declare (indent 1))
  `(progn
     (skip-unless (locate-library "eca"))
     (require 'eca)
     (let* (,@(mapcar (lambda (b)
                        ;; Constructor keywords, not setf: the struct's
                        ;; setf expanders exist only once eca is loaded,
                        ;; after this macro has expanded.
                        `(,(car b) (make-eca--session
                                    :id ,(nth 1 b)
                                    :workspace-folders (list ,@(nthcdr 2 b)))))
                      bindings)
            (eca--sessions nil))
       ,@(mapcar (lambda (b)
                   `(setq eca--sessions
                          (eca-assoc eca--sessions ,(nth 1 b) ,(car b))))
                 bindings)
       ,@body)))

(ert-deftest gm/bagatelle-review-test-eca/pins-the-session-owning-the-reviewed-worktree ()
  "From worktree X's review, the send goes to X's session, not another."
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (let* ((main (directory-file-name gm/bagatelle-review-test-root))
           (wt (expand-file-name "wt" gm/bagatelle-review-test-root)))
      (gm/bagatelle-review-test-git "worktree" "add" "--quiet" "-b" "side" wt)
      (gm/bagatelle-review-test-write "wt/d.txt" "changed in the worktree\n")
      ;; Hash order puts the main session first: a first-match lookup
      ;; (`eca-session-for-root') would pick it for the nested worktree.
      (gm/bagatelle-review-test-with-eca-sessions ((s-main 1 main) (s-wt 2 wt))
        (let* ((default-directory (file-name-as-directory wt))
               (review (gm/bagatelle-review-working-copy))
               opened sent-session sent-prompt)
          (with-current-buffer review
            ;; A stale pin from an earlier send must not win.
            (setq-local eca--session-id-cache 1)
            ;; The reviewed root is the worktree, even when the buffer
            ;; itself sits elsewhere.
            (setq default-directory (file-name-as-directory main))
            (cl-letf (((symbol-function 'hunk-notes--prompt-for-send)
                       (lambda () "review prompt"))
                      ((symbol-function 'eca-chat-open)
                       (lambda (s) (setq opened s)))
                      ((symbol-function 'eca-assert-session-running) #'ignore)
                      ((symbol-function 'eca-chat--get-last-buffer)
                       (lambda (_s) (current-buffer)))
                      ((symbol-function 'eca-chat--send-prompt)
                       (lambda (s p) (setq sent-session s sent-prompt p))))
              (hunk-notes-send-prompt-to-agent 'eca))
            (should (eq opened s-wt))
            (should (eq sent-session s-wt))
            (should (equal sent-prompt "review prompt"))
            (should (eq eca--session-id-cache 2))
            (should (eq (eca-session) s-wt))))))))

(ert-deftest gm/bagatelle-review-test-eca/no-owning-session-refuses-to-send ()
  "With no session for the reviewed repo, error instead of misrouting."
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-write "d.txt" "changed\n")
    (gm/bagatelle-review-test-with-eca-sessions ((s-other 1 (make-temp-name "/tmp/elsewhere-")))
      (with-current-buffer (gm/bagatelle-review-working-copy)
        (setq-local eca--session-id-cache 1)
        (cl-letf (((symbol-function 'eca-chat-open)
                   (lambda (_s) (error "Should not open a chat"))))
          (should-error (gm/bagatelle-review-ensure-eca-chat 'eca "p")
                        :type 'user-error))))))

(ert-deftest gm/bagatelle-review-test-eca/other-agents-are-left-alone ()
  (gm/bagatelle-review-test-with-eca-sessions ()
    (with-temp-buffer
      (should-not (gm/bagatelle-review-ensure-eca-chat 'copy "p"))
      (should-not eca--session-id-cache))))

;;;; Sending with options, and clearing a review

(defun gm/bagatelle-review-test-comment-first-addition ()
  "In the current review buffer, comment on its first added line."
  (goto-char (point-min))
  (re-search-forward "^\\+[^+]")
  (beginning-of-line)
  (hunk-notes-comment-dwim "fix it"))

(defun gm/bagatelle-review-test-commented-working-copy ()
  "Return a working-copy review of a changed d.txt, with one comment."
  (gm/bagatelle-review-test-write "d.txt" "d 1\nd 2 changed\nd 3\nd 4\nd 5\nd 6\nd 7\nd 8\n")
  (let ((review (gm/bagatelle-review-working-copy)))
    (with-current-buffer review
      (gm/bagatelle-review-test-comment-first-addition))
    review))

(defun gm/bagatelle-review-test-send (agent with-diff clear)
  "Send the current review to AGENT as `C-c , s' does.
Answer the \"include the diff\" question WITH-DIFF and the \"clear\"
question CLEAR; return what the `copy' agent put on the kill ring."
  (let ((answers (list with-diff clear))
        (kill-ring nil))
    (cl-letf (((symbol-function 'completing-read)
               (lambda (&rest _) (symbol-name agent)))
              ((symbol-function 'y-or-n-p)
               (lambda (&rest _) (pop answers))))
      (call-interactively #'hunk-notes-send-prompt-to-agent))
    (car kill-ring)))

(ert-deftest gm/bagatelle-review-test-send/without-diff-names-the-command-and-clears ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (with-current-buffer (gm/bagatelle-review-test-commented-working-copy)
      (let* ((file (hunk-notes-storage-file))
             (prompt (progn (should (file-exists-p file))
                            (gm/bagatelle-review-test-send 'copy nil t))))
        (should-not (string-match-p "```diff" prompt))
        (should (string-search (gm/bagatelle-review--diff-command) prompt))
        (should (string-match-p "new line 2:\nfix it" prompt))
        (should-not hunk-notes-comments)
        (should-not (file-exists-p file))))))

(ert-deftest gm/bagatelle-review-test-send/with-diff-and-no-clear-keeps-everything ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (with-current-buffer (gm/bagatelle-review-test-commented-working-copy)
      (let ((prompt (gm/bagatelle-review-test-send 'copy t nil)))
        (should (string-match-p "```diff" prompt))
        (should (string-match-p "^\\+d 2 changed" prompt))
        (should (string-search (gm/bagatelle-review--diff-command) prompt))
        (should (= 1 (length hunk-notes-comments)))
        (should (file-exists-p (hunk-notes-storage-file)))))))

(ert-deftest gm/bagatelle-review-test-prelude/names-the-command-and-is-customizable ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (with-current-buffer (gm/bagatelle-review-test-commented-working-copy)
      (dolist (hunk-notes-prompt-diff-scope '(none commented-hunks full))
        (should (string-prefix-p
                 (format "Here is some feedback on `%s`\n\n## "
                         (gm/bagatelle-review--diff-command))
                 (hunk-notes-generate-prompt)))
        (should (string-search "fix it" (hunk-notes-generate-prompt)))
        (let ((gm/bagatelle-review-prompt-prelude "My own text."))
          (should (string-prefix-p "My own text.\n\n## "
                                   (hunk-notes-generate-prompt))))
        (let ((gm/bagatelle-review-prompt-prelude ""))
          (should (string-prefix-p "## " (hunk-notes-generate-prompt))))))))

(ert-deftest gm/bagatelle-review-test-prelude/unknown-shape-is-left-alone ()
  (should (equal (gm/bagatelle-review--replace-prelude "Something else\n")
                 "Something else\n")))

(ert-deftest gm/bagatelle-review-test-prelude/left-out-when-command-unknown ()
  (with-temp-buffer
    (setq-local hunk-notes-diff-id "vc:*vc-diff*")
    (should (equal (gm/bagatelle-review--replace-prelude
                    "Intro\n\nRepository: x\n\n## Review comments\n\nc\n")
                   "## Review comments\n\nc\n"))))

(defun gm/bagatelle-review-test-hunks (text)
  "Return the part of the diff TEXT from its first `@@' line, or nil."
  (and (string-match "^@@" text) (substring text (match-beginning 0))))

(ert-deftest gm/bagatelle-review-test-prelude/command-prints-the-reviewed-diff ()
  "Run each review's command in a shell, from another directory.
d.txt has one change committed, one staged and one unstaged, so each
kind of review has a different diff."
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-write "d.txt" "one\nd 2\nd 3\nd 4\nd 5\nd 6\nd 7\nd 8\n")
    (gm/bagatelle-review-test-git "commit" "--quiet" "-am" "commit-two")
    (gm/bagatelle-review-test-write "d.txt" "one\ntwo\nd 3\nd 4\nd 5\nd 6\nd 7\nd 8\n")
    (gm/bagatelle-review-test-git "add" "d.txt")
    (gm/bagatelle-review-test-write "d.txt" "one\ntwo\nthree\nd 4\nd 5\nd 6\nd 7\nd 8\n")
    (dolist (open (list #'gm/bagatelle-review-working-copy
                        #'hunk-notes-git-review-working-copy
                        #'gm/bagatelle-review-unstaged
                        #'gm/bagatelle-review-staged
                        #'gm/bagatelle-review-last-commit
                        (lambda () (gm/bagatelle-review-file-since-head "d.txt"))
                        (lambda () (hunk-notes-git-review-range "HEAD~1" "HEAD"))))
      (ert-info ((format "%S" open))
        ;; Two of these share a buffer name, and hunk-notes keeps the old
        ;; base revision when a reused buffer's new review has none.
        (mapc #'kill-buffer (gm/bagatelle-review-test-review-buffers))
        (let ((default-directory gm/bagatelle-review-test-root))
          (with-current-buffer (funcall open)
            (let* ((shown (gm/bagatelle-review-test-hunks
                           (hunk-notes--buffer-diff-string)))
                   (command (gm/bagatelle-review--diff-command))
                   (default-directory temporary-file-directory))
              (should shown)
              (should (equal shown (gm/bagatelle-review-test-hunks
                                    (shell-command-to-string command)))))))))))

(ert-deftest gm/bagatelle-review-test-prelude/command-in-magit-diff-buffers ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (let ((git (format "git -C %s diff --no-ext-diff"
                       (shell-quote-argument
                        (directory-file-name (magit-toplevel))))))
      (pcase-dolist (`(,range ,typearg ,files ,expected)
                     '((nil nil nil "")
                       (nil "--cached" nil " --cached")
                       ("HEAD" nil ("d.txt") " HEAD -- d.txt")))
        (with-current-buffer (magit-diff-setup-buffer range typearg nil files)
          (setq-local hunk-notes-repo-root (magit-toplevel))
          (should (equal (gm/bagatelle-review--diff-command)
                         (concat git expected))))))))

(ert-deftest gm/bagatelle-review-test-send/non-interactive-asks-nothing-and-keeps-comments ()
  "The batch send calls it this way."
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (with-current-buffer (gm/bagatelle-review-test-commented-working-copy)
      (let ((kill-ring nil))
        (cl-letf (((symbol-function 'y-or-n-p)
                   (lambda (&rest _) (error "Asked a question"))))
          (hunk-notes-send-prompt-to-agent 'copy))
        (should (string-match-p "```diff" (car kill-ring)))
        (should (= 1 (length hunk-notes-comments)))))))

(ert-deftest gm/bagatelle-review-test-send/failed-send-keeps-the-comments ()
  "The shell agent with no command configured signals before sending."
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (with-current-buffer (gm/bagatelle-review-test-commented-working-copy)
      (let ((hunk-notes-agent-shell-command nil))
        (should-error (gm/bagatelle-review-test-send 'shell t t) :type 'user-error)
        (should (= 1 (length hunk-notes-comments)))
        (should (file-exists-p (hunk-notes-storage-file)))))))

(ert-deftest gm/bagatelle-review-test-send/agent-that-switches-buffers-still-clears-the-review ()
  "The buffer agent leaves another buffer current; clear the review anyway."
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (let ((review (gm/bagatelle-review-test-commented-working-copy)))
      (with-current-buffer review
        (gm/bagatelle-review-test-send 'buffer t t)
        (should-not (eq (current-buffer) review)))
      (should-not (buffer-local-value 'hunk-notes-comments review)))))

(ert-deftest gm/bagatelle-review-test-clear-key/empties-the-buffer-and-leaves-other-reviews ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((unstaged (gm/bagatelle-review-unstaged))
          (staged (gm/bagatelle-review-staged)))
      (dolist (review (list unstaged staged))
        (with-current-buffer review (gm/bagatelle-review-test-comment-first-addition)))
      (let ((file (with-current-buffer unstaged (hunk-notes-storage-file))))
        (gm/bagatelle-review--clear-key file)
        (should-not (file-exists-p file)))
      (with-current-buffer unstaged
        (should-not hunk-notes-comments)
        ;; Numbering starts over, not from the cleared comments' ids.
        (gm/bagatelle-review-test-comment-first-addition)
        (should (equal "R1" (hunk-notes-comment-id
                             (car hunk-notes-comments)))))
      (with-current-buffer staged
        (should (= 1 (length hunk-notes-comments)))
        (should (file-exists-p (hunk-notes-storage-file)))))))

(defun gm/bagatelle-review-test-write-saved-review (name text)
  "Write TEXT as saved review NAME in `hunk-notes-storage-directory'."
  (write-region text nil (expand-file-name name hunk-notes-storage-directory)
                nil 'silent))

(ert-deftest gm/bagatelle-review-test-saved-reviews/lists-only-readable-reviews-with-comments ()
  (let ((hunk-notes-storage-directory
         (file-name-as-directory (make-temp-file "review-test-store-" t)))
        (review "((metadata (repo-root . \"/r/\") (diff-id . \"d\")) (comments (:id \"R1\") (:id \"R2\")))"))
    (unwind-protect
        (progn
          (gm/bagatelle-review-test-write-saved-review "aaaaaaaaa.el" review)
          ;; Same repo, diff and count: the labels must still differ.
          (gm/bagatelle-review-test-write-saved-review "bbbbbbbbb.el" review)
          (gm/bagatelle-review-test-write-saved-review
           "empty.el" "((metadata (diff-id . \"e\")) (comments))")
          (gm/bagatelle-review-test-write-saved-review "number.el" "42")
          (gm/bagatelle-review-test-write-saved-review "garbage.el" "(((")
          (let ((reviews (gm/bagatelle-review--saved-reviews)))
            (should (equal (mapcar (lambda (r) (file-name-nondirectory (cdr r)))
                                   reviews)
                           '("aaaaaaaaa.el" "bbbbbbbbb.el")))
            (should (string-suffix-p "/r/  d  (2 comments)" (car (car reviews))))
            (should (string-suffix-p "[bbbbbbb]" (car (cadr reviews))))))
      (delete-directory hunk-notes-storage-directory t))))

(ert-deftest gm/bagatelle-review-test-clear-review/defaults-to-the-current-buffers-review ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (gm/bagatelle-review-test-status-fixture)
    (let ((unstaged (gm/bagatelle-review-unstaged))
          (staged (gm/bagatelle-review-staged))
          offered-default)
      (dolist (review (list unstaged staged))
        (with-current-buffer review (gm/bagatelle-review-test-comment-first-addition)))
      (with-current-buffer unstaged
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (_prompt _collection _pred _require _initial _hist
                            default)
                     (setq offered-default default)))
                  ((symbol-function 'y-or-n-p) (lambda (&rest _) t)))
          (gm/bagatelle-review-clear))
        (should (string-match-p "git-unstaged" offered-default))
        (should-not hunk-notes-comments))
      (with-current-buffer staged
        (should (= 1 (length hunk-notes-comments)))))))

(ert-deftest gm/bagatelle-review-test-send-all/no-review-with-comments-is-a-user-error ()
  (cl-letf (((symbol-function 'gm/bagatelle-review-buffers) (lambda () nil))
            ((symbol-function 'hunk-notes-send-prompt-to-agent)
             (lambda (&rest _) (error "Sent something"))))
    (should (equal "No open review buffer has comments"
                   (gm/bagatelle-review-test-error-message #'gm/bagatelle-review-send-all-to-eca)))))

(ert-deftest gm/bagatelle-review-test-send-all/sends-each-review-and-reports-failures ()
  (let (sent)
    (cl-letf (((symbol-function 'gm/bagatelle-review-buffers)
               (lambda () (list (current-buffer) (current-buffer))))
              ((symbol-function 'hunk-notes-send-prompt-to-agent)
               (lambda (agent)
                 (push agent sent)
                 (when (= 2 (length sent)) (user-error "No session")))))
      (gm/bagatelle-review-send-all-to-eca)
      (should (equal sent '(eca eca))))))

(ert-deftest gm/bagatelle-review-test-clear-review/nothing-chosen-or-saved-is-a-user-error ()
  (gm/bagatelle-review-test-with-repo gm/bagatelle-review-test-status-files
    (should (equal "No saved review has comments"
                   (gm/bagatelle-review-test-error-message #'gm/bagatelle-review-clear)))
    (let ((review (gm/bagatelle-review-test-commented-working-copy)))
      (with-current-buffer review
        (cl-letf (((symbol-function 'completing-read) (lambda (&rest _) "")))
          (should (equal "No review chosen"
                         (gm/bagatelle-review-test-error-message
                          #'gm/bagatelle-review-clear))))
        (should (= 1 (length hunk-notes-comments)))))))

;;;; gm/bagatelle-review--skip-flydiff-scratch

(defvar gm/bagatelle-review-test-diff-text
  "diff --git a/f b/f\n--- a/f\n+++ b/f\n@@ -1 +1 @@\n-a\n+b\n"
  "Minimal unified diff text for auto-enable tests.")

(ert-deftest gm/bagatelle-review-test-hunk-notes-auto-enable/skips-diff-hl-flydiff-scratch ()
  "diff-hl's hidden flydiff scratch buffer is never review-annotated."
  (with-temp-buffer
    (insert gm/bagatelle-review-test-diff-text)
    (rename-buffer " *diff-hl-diff*" t)
    (let ((hunk-notes-auto-enable-in-diff-buffers t))
      (diff-mode)
      (should-not hunk-notes-mode)
      (should-not hunk-notes--auto-enabled))))

(ert-deftest gm/bagatelle-review-test-hunk-notes-auto-enable/still-enables-in-a-visible-diff ()
  "Ordinary diff-mode buffers auto-enable, as the Customize setting says."
  (with-temp-buffer
    (insert gm/bagatelle-review-test-diff-text)
    (rename-buffer "*hunk-notes-auto-enable*")
    (let ((hunk-notes-auto-enable-in-diff-buffers t))
      (diff-mode)
      (should hunk-notes-mode)
      (should hunk-notes--auto-enabled))))

(provide 'bagatelle--eca-diff-hl-hunk-notes-test)
;;; bagatelle--eca-diff-hl-hunk-notes-test.el ends here
