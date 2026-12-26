;;; bagatelle--eca-diff-hl-hunk-notes.el --- Review agent-made changes with diff-hl and hunk-notes, sent to ECA  -*- lexical-binding: t -*-

;; Copyright (C) 2026 Guillaume Marceau

;; Author: Guillaume Marceau
;; URL: https://github.com/gmarceau/emacs-bagatelle--eca-diff-hl-hunk-notes
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (diff-hl "1.10.0") (magit "4.0"))
;; Keywords: vc, tools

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

;; Glue between ECA, diff-hl and hunk-notes for reviewing the changes
;; a coding agent made.  See README.md:
;; https://github.com/gmarceau/emacs-bagatelle--eca-diff-hl-hunk-notes

;;; Code:

(require 'diff-hl)
(require 'diff-hl-flydiff)
(require 'diff-hl-show-hunk)
(require 'hunk-notes)
(require 'seq)
(require 'subr-x)

;; magit loads on the first review, and eca and f on the first send to
;; ECA.  These declarations keep the byte-compiler quiet until then.
(defvar magit-buffer-diff-range)
(defvar magit-buffer-diff-typearg)
(defvar magit-buffer-diff-args)
(defvar magit-buffer-diff-files)
(defvar magit-buffer-revision)
(defvar magit-range-re)
(defvar eca--sessions)
(defvar eca--session-id-cache)
(defvar diff-hl-next-previous-hunk-auto-recenter)
(defvar hunk-notes-prompt-diff-scope)   ; let-bound below; keep it dynamic
(defvar hunk-notes-storage-directory)
(defvar hunk-notes-comments)
(defvar hunk-notes-show-comments-on-enable)
(declare-function diff-hl-magit-post-refresh "diff-hl")
(declare-function hunk-notes-git-review-revision "hunk-notes-git")
(declare-function hunk-notes-git-review-range "hunk-notes-git")
(declare-function magit-git-string "magit-git")
(declare-function magit-git-insert "magit-git")
(declare-function magit-toplevel "magit-git")
(declare-function magit-split-range "magit-git")
(declare-function magit-commit-at-point "magit-git")
(declare-function magit-file-at-point "magit-git")
(declare-function magit-file-relative-name "magit-git")
(declare-function magit-current-section "magit-section")
(declare-function magit-section-match "magit-section")
(declare-function magit-section-lineage "magit-section")
(declare-function magit-section-value-if "magit-section")
(declare-function magit-diff-hunk-line "magit-diff")
(declare-function eca-vals "eca-util")
(declare-function eca--session-workspace-folders "eca-util")
(declare-function eca--session-id "eca-util")
(declare-function eca-chat-open "eca-chat")
(declare-function f-same? "f")
(declare-function f-ancestor-of? "f")

(defgroup gm/bagatelle-review nil
  "Review agent-made changes with diff-hl and hunk-notes."
  :group 'tools
  :prefix "gm/bagatelle-review-")

(defcustom gm/bagatelle-review-prompt-prelude
  "Here is some feedback on `%s`"
  "Text that opens the prompt, before the diff and the comments.
Each \"%s\" in it becomes the command that prints the reviewed diff,
the one the line numbers in the prompt refer to.  When that command
is not known, as in a diff buffer that VC made, a text with \"%s\" in
it is left out.  When blank, the prompt has no opening text.

It replaces all that hunk-notes writes there: the repository, backend
and revisions, its instructions, and the text of
`hunk-notes-prompt-response-format', which then has no effect."
  :type 'string)

;;; diff-hl

(defun gm/bagatelle-review--diff-hl-hunk-to-top (fn &rest args)
  "Put a hunk you jump to on the top line of the window.
This happens only when the hunk was off-screen.  Without it, a jump
below the window leaves the hunk on the bottom line, mostly out of
view, when `scroll-conservatively' is high.  It replaces diff-hl's
own centering (`diff-hl-next-previous-hunk-auto-recenter').

Around advice: FN is `diff-hl-next-hunk' and ARGS its arguments."
  (let ((wanted diff-hl-next-previous-hunk-auto-recenter))
    (let ((diff-hl-next-previous-hunk-auto-recenter nil))
      (apply fn args))
    (when (and wanted (not (pos-visible-in-window-p)))
      (recenter 0))))

;; Fringe bars in every file, kept current while an agent edits files
;; behind open buffers, and redrawn after magit commits or stages.
(global-diff-hl-mode)
(diff-hl-flydiff-mode)
(add-hook 'magit-post-refresh-hook #'diff-hl-magit-post-refresh)
;; A click on a fringe bar pops up that hunk (C-x v * is the keyboard form).
(global-diff-hl-show-hunk-mouse-mode)
;; Hunk jumps (C-x v ] and C-x v [) put an off-screen hunk at the top.
(setq diff-hl-next-previous-hunk-auto-recenter t)
(advice-add 'diff-hl-next-hunk :around #'gm/bagatelle-review--diff-hl-hunk-to-top)

;; C-x v s stages the hunk at point, in buffers that show diff-hl bars.
;; It takes the place of `vc-create-tag' there.  diff-hl's own C-x v S
;; still works.
(keymap-set diff-hl-command-map "s" #'diff-hl-stage-dwim)

;; C-x v r sets the revision the fringe bars compare against, for this
;; project; C-x v R sets it for every repository; C-u resets it.  After
;; an agent commits, point the bars at the revision before its work and
;; they keep showing its changes.  The keys are on VC's prefix map, so
;; they also work in log-view and annotate buffers, where the default
;; is the revision at point.  They take the place of `vc-retrieve-tag'
;; and `vc-rename-file'.
(keymap-set vc-prefix-map "r" #'diff-hl-set-reference-rev-in-project)
(keymap-set vc-prefix-map "R" #'diff-hl-set-reference-rev)

;;; Entry points

(defvar-keymap gm/bagatelle-review-entry-map
  :doc "Keys that start a hunk-notes review, bound on `C-c ,' at load.
`C-c ,' is the prefix hunk-notes uses in its own buffers.  Where
hunk-notes is on (a review buffer, a magit diff), its own keys win
over these.  The less used commands are one level down, on `o'."
  "w" #'gm/bagatelle-review-working-copy
  "u" #'gm/bagatelle-review-unstaged
  "i" #'gm/bagatelle-review-staged
  "h" #'gm/bagatelle-review-last-commit
  "r" #'hunk-notes-git-review-revision
  "m" #'gm/bagatelle-review-magit-current
  "o f" #'gm/bagatelle-review-file-since-head
  "o r" #'hunk-notes-git-review-range
  "o d" #'hunk-notes-current-diff-buffer)

(keymap-global-set "C-c ," gm/bagatelle-review-entry-map)

(defun gm/bagatelle-review--magit-commit-at-point ()
  "Return the commit point is on in a magit buffer, or nil.
Point is on a commit when it is on a commit line, on a file or hunk
shown inside a commit, or on a branch or tag name."
  (or (seq-some (lambda (section) (magit-section-value-if 'commit section))
                (and (magit-current-section)
                     (magit-section-lineage (magit-current-section) t)))
      (magit-commit-at-point)))

(defun gm/bagatelle-review--magit-in-place ()
  "Turn hunk-notes on in this magit diff or revision buffer.
Point stays where it is.  When hunk-notes is already on, only say
so.  Return the buffer."
  (if hunk-notes-mode
      (message "%s" (substitute-command-keys
                     "Already reviewing this buffer: \\[hunk-notes-comment-dwim] comments, \\[hunk-notes-toggle-comments] shows or hides the comments"))
    (apply #'hunk-notes-start
           (append (hunk-notes--infer-auto-metadata 'magit)
                   (list :comments-visible hunk-notes-show-comments-on-enable))))
  (current-buffer))

(defun gm/bagatelle-review-magit-current ()
  "Review what point is on in a magit buffer.
- On a file or hunk under Unstaged changes or Staged changes: open
  the unstaged or the staged review, at that file and line.  On the
  section heading, open it at the top.
- On a commit (in the log, the refs or the recent commits), or on a
  file or hunk shown inside a commit: open the review of that
  commit, at the file at point when there is one.
- In a magit diff or revision buffer: turn hunk-notes on in that
  buffer.  Point stays.

Anywhere else, signal a user-error that says what this can review.
In a review buffer, signal a user-error too: a review buffer is not
a magit buffer, and it already has its review.

Return the buffer that holds the review."
  (interactive)
  (require 'magit)
  (cond
   ((and (derived-mode-p 'diff-mode) hunk-notes-mode)
    (user-error "%s" (substitute-command-keys
                      "Already in a review buffer: \\[gm/bagatelle-review-working-copy] reviews the working copy, \\[hunk-notes-git-review-revision] another revision")))
   ;; Revision buffers derive from `magit-diff-mode'.
   ((derived-mode-p 'magit-diff-mode)
    (gm/bagatelle-review--magit-in-place))
   ((not (derived-mode-p 'magit-mode))
    (user-error "Not in a magit buffer: this reviews the commit, file or hunk at point in magit"))
   ((magit-section-match [* untracked])
    (user-error "An untracked file has no diff: stage it first, then review it"))
   ((magit-section-match [* unstaged])
    (gm/bagatelle-review-unstaged))
   ((magit-section-match [* staged])
    (gm/bagatelle-review-staged))
   ((gm/bagatelle-review--magit-commit-at-point)
    (gm/bagatelle-review--review-commit
     (gm/bagatelle-review--magit-commit-at-point)))
   (t
    (user-error "Nothing to review here: put point on a commit, or on a file or hunk under Staged or Unstaged changes"))))

;; hunk-notes does not bind `C-c , m' itself; this makes the key reach
;; the command, and its refusal, inside review buffers too.
(keymap-set hunk-notes-mode-map "C-c , m" #'gm/bagatelle-review-magit-current)

;;; Storage keys

;; hunk-notes saves the comments of a review under a key.  The forms in
;; this section make every review of one commit use one key,
;; "git-revision:<full SHA>", whichever command or magit buffer opened
;; it, so its comments are in one place.

(defun gm/bagatelle-review-canonical-rev (rev)
  "Return the full SHA of the commit REV names, or REV when it names none.
A short SHA, a branch, a tag and HEAD all give the same answer for
the same commit, so one commit has one set of comments.  REV comes
back unchanged, with no error, when it names no commit or when git
or magit is missing."
  (or (and rev
           (ignore-errors (require 'magit)) ; defines magit-git-string
           (ignore-errors
             (let ((sha (magit-git-string "rev-parse" (concat rev "^{commit}"))))
               (and (stringp sha) (not (string-empty-p sha)) sha))))
      rev))

(defun gm/bagatelle-review--canonicalize-revision (fn revision)
  "Review a commit under its full SHA, however REVISION spells it.
Without this, HEAD, a branch name and a short SHA each start a
separate set of comments for the same commit.

Around advice: FN is `hunk-notes-git-review-revision'."
  (funcall fn (gm/bagatelle-review-canonical-rev revision)))

(defun gm/bagatelle-review--canonicalize-range (fn base target)
  "Review a range under the full SHAs of BASE and TARGET.
Without this, two spellings of the same range each start a separate
set of comments.

Around advice: FN is `hunk-notes-git-review-range'."
  (funcall fn (gm/bagatelle-review-canonical-rev base)
           (gm/bagatelle-review-canonical-rev target)))

(advice-add 'hunk-notes-git-review-revision :around
            #'gm/bagatelle-review--canonicalize-revision)
(advice-add 'hunk-notes-git-review-range :around
            #'gm/bagatelle-review--canonicalize-range)

(defun gm/bagatelle-review--magit-git-metadata (plist)
  "Return review metadata that gives this magit buffer a git storage key.
With it, the comments you make in a magit buffer are the ones the
review commands show for the same changes:

- a revision buffer (RET on a commit) shares the commit's review,
  key \"git-revision:<full SHA>\";
- a diff of a range X..Y shares the range review, key
  \"git-range:<base>..<target>\";
- a diff of the working tree against HEAD shares the working-copy
  review, key \"git-working-copy\".

Return nil for any other magit buffer (unstaged, staged, a diff
against another base).  The caller then keeps hunk-notes' own key,
\"magit:<buffer name>\".  That key is not enough alone: it changes
meaning when magit reuses the buffer for another commit.

PLIST is the metadata hunk-notes inferred; its :repo-root is kept."
  (let* ((common (list :repo-root (plist-get plist :repo-root)
                       :backend 'git
                       :preserve-major-mode t))
         (diff-range (and (derived-mode-p 'magit-diff-mode)
                          magit-buffer-diff-range
                          (not (equal magit-buffer-diff-typearg "--no-index"))
                          (not (equal magit-buffer-diff-typearg "--cached"))
                          (not (member "-R" magit-buffer-diff-args))
                          magit-buffer-diff-range)))
    (cond
     ;; A revision buffer (RET on a commit): one commit.
     ((and (derived-mode-p 'magit-revision-mode)
           magit-buffer-revision)
      (let ((rev (gm/bagatelle-review-canonical-rev magit-buffer-revision)))
        (append common
                (list :target-revision rev
                      :diff-id (format "git-revision:%s" rev)))))
     ;; A range diff (X..Y, or X...Y via its merge base).
     ((and diff-range
           (string-match magit-range-re diff-range)
           (magit-split-range diff-range))
      (let* ((pair (magit-split-range diff-range))
             (base (gm/bagatelle-review-canonical-rev (car pair)))
             (target (gm/bagatelle-review-canonical-rev (cdr pair))))
        (append common
                (list :base-revision base
                      :target-revision target
                      :diff-id (format "git-range:%s..%s" base target)))))
     ;; A single-revision diff naming HEAD: the working tree vs HEAD,
     ;; the same relation the working-copy review shows.
     ((and diff-range
           (not (string-match magit-range-re diff-range))
           (equal (gm/bagatelle-review-canonical-rev diff-range)
                  (gm/bagatelle-review-canonical-rev "HEAD")))
      (append common
              (list :base-revision "HEAD"
                    :target-revision "working-copy"
                    :diff-id "git-working-copy"))))))

(defun gm/bagatelle-review--infer-auto-metadata-git-keys (fn context)
  "Make a magit buffer share its comments with the review commands.
A comment made on a commit in magit's revision buffer then shows in
that commit's review buffer, and the reverse.  Without this, magit
buffers keep their comments apart, under the buffer's name.  See
`gm/bagatelle-review--magit-git-metadata' for which buffers share.

Around advice: FN is `hunk-notes--infer-auto-metadata' and CONTEXT
its argument."
  (let ((plist (funcall fn context)))
    (if (and (eq context 'magit) (derived-mode-p 'magit-mode))
        (or (gm/bagatelle-review--magit-git-metadata plist) plist)
      plist)))

(advice-add 'hunk-notes--infer-auto-metadata :around
            #'gm/bagatelle-review--infer-auto-metadata-git-keys)

;;; Auto-enable

(defun gm/bagatelle-review--skip-flydiff-scratch (fn)
  "Keep hunk-notes off in the hidden buffer diff-hl draws its bars from.
diff-hl re-renders that buffer, \" *diff-hl-diff*\", at every idle
refresh.  Without this, each refresh would load a review and print
the enable hint for a buffer nobody sees.  Only that buffer is
skipped: diff-hl's staging buffer and the magit and VC diff buffers
are shown to you, so they stay annotatable.

Around advice: FN is `hunk-notes--maybe-auto-enable'."
  (unless (string= (buffer-name) " *diff-hl-diff*")
    (funcall fn)))

(advice-add 'hunk-notes--maybe-auto-enable :around
            #'gm/bagatelle-review--skip-flydiff-scratch)

(defun gm/bagatelle-review--magit-refresh ()
  "Turn hunk-notes on in a magit diff or revision buffer once it is drawn.
When hunk-notes is already on, draw its comments again: a refresh
erases them with the text.

hunk-notes itself turns on from magit's mode hooks.  Those run before
magit knows which commit or range the buffer shows, so the review
could not get its storage key there.  This runs after each refresh,
when the buffer is complete, and so also picks up the new commit
when magit reuses the buffer.  The status, log and other magit
buffers are left alone."
  (when (derived-mode-p 'magit-diff-mode 'magit-revision-mode)
    (if hunk-notes-mode
        (hunk-notes-render-comments)
      (hunk-notes--maybe-auto-enable))))

;; Move hunk-notes' auto-enable in magit from the mode hooks to the
;; refresh hook; `gm/bagatelle-review--magit-refresh' says why.
(with-eval-after-load 'magit
  (remove-hook 'magit-diff-mode-hook #'hunk-notes--maybe-auto-enable)
  (remove-hook 'magit-revision-mode-hook #'hunk-notes--maybe-auto-enable)
  (add-hook 'magit-refresh-buffer-hook #'gm/bagatelle-review--magit-refresh))

;;; Sending to ECA

;; The forms in this section send each review to the ECA chat of the
;; session that works in the reviewed repository.  ECA alone would
;; pick the session from the review buffer, which can belong to
;; another checkout.

(defun gm/bagatelle-review--review-root ()
  "Return the root directory of the repository this buffer reviews.
A review is sent to the ECA session that owns this directory.  It is
the repository hunk-notes recorded for the review.  For a buffer
with no review, it is the git root of the buffer's file or
directory, or that directory itself outside git."
  (let ((dir (or (and (boundp 'hunk-notes-repo-root) hunk-notes-repo-root)
                 (and buffer-file-name (file-name-directory buffer-file-name))
                 default-directory)))
    (or (and (not (and (boundp 'hunk-notes-repo-root) hunk-notes-repo-root))
             (ignore-errors
               (require 'magit)
               (let ((default-directory (file-name-as-directory dir)))
                 (magit-toplevel))))
        dir)))

(defun gm/bagatelle-review--eca-session-for-root (root)
  "Return the ECA session that owns the directory ROOT, or nil.
A session owns ROOT when one of its workspace folders is ROOT or
contains it.  When several do, the deepest folder wins: a git
worktree nested in its main checkout gets its own session, not the
main checkout's."
  (let ((root (directory-file-name (expand-file-name root)))
        best best-length)
    (dolist (session (eca-vals eca--sessions))
      (dolist (folder (eca--session-workspace-folders session))
        (when (and (or (f-same? folder root) (f-ancestor-of? folder root))
                   (or (null best) (> (length folder) best-length)))
          (setq best session
                best-length (length folder)))))
    best))

(defun gm/bagatelle-review-pin-eca-session ()
  "Tie this review buffer to the ECA session of the reviewed repository.
From then on, what this buffer sends goes to that session's chat,
whatever session the buffer was tied to before.  Return the session.
Signal a user-error when no session owns the repository: the review
is not sent to a guessed chat."
  (let* ((root (gm/bagatelle-review--review-root))
         (session (gm/bagatelle-review--eca-session-for-root root)))
    (unless session
      (user-error "No ECA session owns %s; start one there first (M-x eca)"
                  (abbreviate-file-name root)))
    (setq-local eca--session-id-cache (eca--session-id session))
    session))

(defun gm/bagatelle-review-ensure-eca-chat (agent _prompt)
  "Open the chat of the reviewed repository before a review goes to ECA.
The review then lands in that chat, not in the chat you last used.
Do nothing when AGENT is not `eca'.  See
`gm/bagatelle-review-pin-eca-session'.

On `hunk-notes-before-send-functions'."
  (when (and (eq agent 'eca) (require 'eca nil t))
    (let ((session (gm/bagatelle-review-pin-eca-session)))
      (ignore-errors (eca-chat-open session)))))

(add-hook 'hunk-notes-before-send-functions #'gm/bagatelle-review-ensure-eca-chat)

(defun gm/bagatelle-review-buffers ()
  "Return the open review buffers that have at least one comment.
These are the reviews `gm/bagatelle-review-send-all-to-eca' sends."
  (let (buffers)
    (dolist (buf (buffer-list))
      (when (and (buffer-local-value 'hunk-notes-mode buf)
                 (buffer-local-value 'hunk-notes-comments buf))
        (push buf buffers)))
    (nreverse buffers)))

(defun gm/bagatelle-review-send-all-to-eca ()
  "Send every open review that has comments to its ECA chat.
Each review is its own message, the same one a send from its buffer
gives, in the chat of the session that owns its repository.  Reviews
with no comments are skipped.  When a review cannot be sent, the
others still go, and the message at the end names the failures.

This saves a visit to each review buffer when several are open."
  (interactive)
  (let ((buffers (gm/bagatelle-review-buffers))
        (sent 0)
        (problems nil))
    (dolist (buf buffers)
      (condition-case err
          (with-current-buffer buf
            (hunk-notes-send-prompt-to-agent 'eca)
            (setq sent (1+ sent)))
        ((user-error error)
         (push (format "%s: %s" (buffer-name buf)
                       (error-message-string err))
               problems))))
    (unless buffers
      (user-error "No open review buffer has comments"))
    (message "Sent %d review prompt%s%s"
             sent (if (= sent 1) "" "s")
             (if problems
                 (format "; failed %s"
                         (mapconcat #'identity (nreverse problems) "; "))
               ""))))

;;; The prompt's opening text

(defun gm/bagatelle-review--diff-args ()
  "Return the command, as a list, that prints the diff under review.
The list starts with the program, git or jj, and leaves out the
repository.  Return nil when the command is not known."
  (let ((id (or hunk-notes-diff-id ""))
        (base hunk-notes-base-revision)
        (target hunk-notes-target-revision)
        (diff '("git" "diff" "--no-ext-diff")))
    (cond
     ;; magit's own diff buffer.  The modes derived from it (stash,
     ;; merge preview) build their diffs in other ways.
     ((eq major-mode 'magit-diff-mode)
      (append diff
              (and magit-buffer-diff-typearg (list magit-buffer-diff-typearg))
              (and (member "-R" magit-buffer-diff-args) '("-R"))
              (and magit-buffer-diff-range (list magit-buffer-diff-range))
              (and magit-buffer-diff-files
                   (cons "--" magit-buffer-diff-files))))
     ;; hunk-notes' own working-copy review has this key too, but no
     ;; base: it is a plain `git diff'.
     ((equal id "git-working-copy") (append diff (and base (list base))))
     ((equal id "git-unstaged") diff)
     ((equal id "git-staged") (append diff '("--cached")))
     ((string-prefix-p "git-file:" id)
      (append diff (list "HEAD" "--" (string-remove-prefix "git-file:" id))))
     ((string-prefix-p "git-revision:" id) (list "git" "show" target))
     ((string-prefix-p "git-range:" id) (append diff (list base target)))
     ((equal id "jj-working-copy") '("jj" "diff"))
     ((string-prefix-p "jj-revision:" id) (list "jj" "diff" "-r" target))
     ((string-prefix-p "jj-range:" id)
      (list "jj" "diff" "--from" base "--to" target)))))

(defun gm/bagatelle-review--diff-command ()
  "Return the shell command that prints the diff under review, or nil.
It names the repository, so it works from any directory."
  (when-let* ((args (gm/bagatelle-review--diff-args)))
    (mapconcat #'shell-quote-argument
               (append (list (car args)
                             (if (equal (car args) "jj") "-R" "-C")
                             (directory-file-name
                              (expand-file-name (or hunk-notes-repo-root
                                                    default-directory))))
                       (cdr args))
               " ")))

(defun gm/bagatelle-review--prelude ()
  "Return the opening text for a prompt from this buffer, maybe empty.
See the option `gm/bagatelle-review-prompt-prelude'."
  (let* ((text gm/bagatelle-review-prompt-prelude)
         (command (and (string-search "%s" text)
                       (gm/bagatelle-review--diff-command))))
    (cond
     ((string-blank-p text) "")
     (command (string-replace "%s" command text))
     ((string-search "%s" text) "")
     (t text))))

(defun gm/bagatelle-review--replace-prelude (prompt)
  "Return PROMPT with your own opening text in place of hunk-notes'.
Return PROMPT unchanged when hunk-notes' text is not found in it.

Filter-return advice on `hunk-notes-generate-prompt'."
  (let* ((case-fold-search nil)
         (start (string-match "^Repository: " prompt))
         (end (and start
                   (string-match "^## \\(?:Diff\\|Review comments\\)"
                                 prompt start))))
    (if (not end)
        prompt
      (let ((prelude (gm/bagatelle-review--prelude)))
        (concat prelude
                (unless (string-empty-p prelude) "\n\n")
                (substring prompt end))))))

(advice-add 'hunk-notes-generate-prompt :filter-return
            #'gm/bagatelle-review--replace-prelude)

;;; Send options and clearing

;; The forms in this section ask two questions at every send (include
;; the diff? clear the comments after?) and give a command that clears
;; a saved review.  A review is one round of a loop: comment, send, the
;; agent fixes, review again.  hunk-notes keeps the comments after a
;; send, so without clearing, the comments of earlier rounds pile up.

(defun gm/bagatelle-review--read-saved-review (file)
  "Return (METADATA . COMMENT-COUNT) read from the saved review FILE.
Return nil when FILE cannot be read or is not a saved review."
  (ignore-errors
    (let ((data (with-temp-buffer
                  (insert-file-contents file)
                  (goto-char (point-min))
                  (read (current-buffer)))))
      (cons (cdr (assq 'metadata data))
            (length (cdr (assq 'comments data)))))))

(defun gm/bagatelle-review--saved-reviews ()
  "Return an alist (LABEL . FILE) of the saved reviews that have comments.
LABEL is what `gm/bagatelle-review-clear' shows: the repository, the
review key and the number of comments.  When two labels would be
the same, the second also gets the start of its file name."
  (let (alist)
    (dolist (file (and (file-directory-p hunk-notes-storage-directory)
                       (directory-files hunk-notes-storage-directory t
                                        "\\.el\\'")))
      (pcase (gm/bagatelle-review--read-saved-review file)
        (`(,meta . ,(and count (pred (< 0))))
         (let ((label (format "%s  %s  (%d comment%s)"
                              (abbreviate-file-name
                               (or (cdr (assq 'repo-root meta)) "?"))
                              (or (cdr (assq 'diff-id meta)) "?")
                              count (if (= count 1) "" "s"))))
           (when (assoc label alist)
             (setq label (format "%s [%s]" label
                                 (string-limit (file-name-base file) 7))))
           (push (cons label file) alist)))))
    (nreverse alist)))

(defun gm/bagatelle-review--clear-key (file)
  "Delete every comment of the review saved in FILE.
The comments also go from any open buffer that shows this review,
and FILE is deleted, so the next review under the same key starts
empty."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (bound-and-true-p hunk-notes-mode)
                 (equal (expand-file-name (hunk-notes-storage-file))
                        (expand-file-name file)))
        (setq hunk-notes-comments nil)
        (hunk-notes--sync-id-counter nil)
        (hunk-notes--maybe-refresh))))
  (when (file-exists-p file)
    (delete-file file)))

(defun gm/bagatelle-review-clear ()
  "Choose a saved review and delete all its comments, after you confirm.
The choices are the saved reviews that have comments; the default
is the review of the current buffer.  Use it when you sent a review
without clearing it and the agent's fixes are now in."
  (interactive)
  (let* ((reviews (or (gm/bagatelle-review--saved-reviews)
                      (user-error "No saved review has comments")))
         (current (and (bound-and-true-p hunk-notes-mode)
                       (expand-file-name (hunk-notes-storage-file))))
         (default (car (rassoc current reviews)))
         (label (completing-read
                 (format-prompt "Clear the comments of review" default)
                 reviews nil t nil nil default))
         (file (or (cdr (assoc label reviews))
                   (user-error "No review chosen"))))
    (when (y-or-n-p (format "Clear %s? " label))
      (gm/bagatelle-review--clear-key file)
      (message "Cleared %s" label))))

(defun gm/bagatelle-review--send-with-options (fn agent)
  "Ask two questions when you send a review, then send it.
The questions: include the literal diff in the prompt?  Clear the
comments after sending?  The answers are not remembered.  A send
from Lisp, such as `gm/bagatelle-review-send-all-to-eca', asks
nothing and clears nothing.

The comments are cleared only once the send returns without error,
so a send that fails keeps them.  That does not prove the agent got
the prompt: ECA delivers it later, and the `copy' and `buffer'
agents submit nothing.

Around advice: FN is `hunk-notes-send-prompt-to-agent' and AGENT its
argument."
  (if (not (called-interactively-p 'any))
      (funcall fn agent)
    (let* ((with-diff (y-or-n-p "Include the literal diff in the prompt? "))
           (clear (y-or-n-p "Clear the comments after sending? "))
           (review (current-buffer))
           (file (hunk-notes-storage-file))
           (hunk-notes-prompt-diff-scope
            (cond ((not with-diff) 'none)
                  ((eq hunk-notes-prompt-diff-scope 'none) 'commented-hunks)
                  (t hunk-notes-prompt-diff-scope))))
      (funcall fn agent)
      (when clear
        (with-current-buffer review
          (gm/bagatelle-review--clear-key file))))))

(advice-add 'hunk-notes-send-prompt-to-agent :around
            #'gm/bagatelle-review--send-with-options)

;;; Reviews of the working copy, unstaged, staged and commits

;; The commands in this section each open a review buffer on one diff,
;; at the file and line point was on.  They use review buffers, not
;; magit's diff buffers, because each has a storage key that does not
;; change: git-working-copy, git-unstaged, git-staged, git-file:<file>
;; and git-revision:<full SHA>.

(defun gm/bagatelle-review--git-output (&rest args)
  "Return the output of `git ARGS' run in `default-directory'."
  (require 'magit)                     ; magit-git-insert
  (with-temp-buffer
    (apply #'magit-git-insert args)
    (buffer-string)))

(defun gm/bagatelle-review--has-hunk-p (diff)
  "Return non-nil when the DIFF text has at least one hunk."
  (string-match-p "^@@" diff))

(defun gm/bagatelle-review--review-git-diff (name args empty-message &rest metadata)
  "Open the output of `git ARGS' as a review in the buffer NAME.
Return the buffer.  When the output has no hunk, signal a user-error
with EMPTY-MESSAGE and open nothing.  METADATA is a plist for
`hunk-notes-open-diff-buffer'; the repository root is added to it."
  (require 'magit)                     ; magit-toplevel
  (let* ((root (magit-toplevel))
         (default-directory (or root (user-error "Not in a Git repository")))
         (diff (apply #'gm/bagatelle-review--git-output args)))
    (unless (gm/bagatelle-review--has-hunk-p diff)
      (user-error "%s" empty-message))
    (apply #'hunk-notes-open-diff-buffer name diff
           :repo-root root :backend 'git metadata)))

(defun gm/bagatelle-review--require-commit-patches (rev)
  "Signal a user-error unless the commit REV changes at least one line.
A merge commit or an empty commit has nothing to comment on.  Without
this check, its review would open a buffer that holds only the
commit message."
  (unless (gm/bagatelle-review--has-hunk-p
           (gm/bagatelle-review--git-output "show" "--format=" "--patch" rev))
    (user-error "No changes to review in %s" rev)))

(defun gm/bagatelle-review--magit-location ()
  "Return (FILE LINE) for point in a magit buffer, or nil off any file.
LINE is the line number in the new version of FILE when point is in
a hunk, else nil."
  (when-let* ((file (magit-file-at-point)))
    (let ((section (magit-current-section)))
      (list file (and (magit-section-match 'hunk section)
                      (magit-diff-hunk-line section nil))))))

(defun gm/bagatelle-review--file-location ()
  "Return (FILE LINE) for point in a buffer that shows a file, or nil.
LINE counts from the start of the file, even in a narrowed buffer.
Indirect buffers and magit's blob buffers count as showing a file."
  (when-let* ((file (magit-file-relative-name)))
    (list file (line-number-at-pos nil t))))

(defun gm/bagatelle-review--location-at-point ()
  "Return (FILE LINE) for point, or nil when point is on no file.
FILE is relative to the repository root.  LINE can be nil.  In a
magit buffer this is the file or hunk at point; elsewhere it is the
file the buffer shows."
  (require 'magit)                     ; magit-file-at-point etc.
  (if (derived-mode-p 'magit-mode)
      (gm/bagatelle-review--magit-location)
    (gm/bagatelle-review--file-location)))

(defun gm/bagatelle-review--diff-file-bounds (file)
  "Return (START . END) of the part of this diff buffer that is about FILE.
START is the `diff --git' line of FILE; END is the next such line or
the end of the buffer.  Return nil when FILE is not in the diff.  A
file name that git quotes (non-ASCII, tab, quote, backslash) is not
found."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward
           (concat "^diff --git a/.* b/" (regexp-quote file) "$") nil t)
      (cons (pos-bol)
            (if (re-search-forward "^diff --git " nil t)
                (pos-bol)
              (point-max))))))

(defun gm/bagatelle-review--hunk-line-position (line end)
  "Return the position of line LINE of the new file, in the hunks after point.
The search stops at END.  When LINE itself is not in a hunk, the
answer is the next line of the new file that is.  Return nil when
every hunk ends before LINE."
  (save-excursion
    (catch 'found
      (while (re-search-forward "^@@ -[0-9,]+ \\+\\([0-9]+\\)" end t)
        (let ((new (string-to-number (match-string 1))))
          (forward-line 1)
          (while (and (< (point) end)
                      (memq (char-after) '(?\s ?- ?+ ?\\)))
            (when (memq (char-after) '(?\s ?+))
              (when (>= new line) (throw 'found (point)))
              (setq new (1+ new)))
            (forward-line 1)))))))

(defun gm/bagatelle-review--diff-position (file line)
  "Return the position of line LINE of FILE in this diff buffer, or nil.
When LINE is not in a hunk, the answer is the next line of the new
file that is.  When LINE is nil or past the last hunk, it is the
`diff --git' line of FILE.  Return nil when FILE is not in the diff."
  (when-let* ((bounds (gm/bagatelle-review--diff-file-bounds file)))
    (or (and line
             (save-excursion
               (goto-char (car bounds))
               (gm/bagatelle-review--hunk-line-position line (cdr bounds))))
        (car bounds))))

(defun gm/bagatelle-review--open-at-location (open)
  "Open a review with OPEN and put point on the file and line you came from.
OPEN is a function that opens a review buffer and returns it.  The
file and line are the ones at point before the call (see
`gm/bagatelle-review--location-at-point').  Point stays at the top
of the review when that file is not in its diff.  Point is then
centered in the window.  Return the buffer."
  (pcase-let* ((`(,file ,line) (gm/bagatelle-review--location-at-point))
               (buf (funcall open)))
    (with-current-buffer buf
      (goto-char (or (and file (gm/bagatelle-review--diff-position file line))
                     (point-min)))
      (recenter-top-bottom))
    buf))

(defun gm/bagatelle-review--review-commit (rev)
  "Open the review of the commit REV, at the file and line at point.
Signal a user-error, and open nothing, when REV changes no line.
The review is keyed by the full SHA of REV."
  (gm/bagatelle-review--open-at-location
   (lambda ()
     (gm/bagatelle-review--require-commit-patches rev)
     (hunk-notes-git-review-revision rev))))

(defun gm/bagatelle-review-working-copy ()
  "Review every change since HEAD, at the file and line at point.
Staged and unstaged changes show together (`git diff HEAD').
hunk-notes' own `hunk-notes-git-review-working-copy' leaves out what
is staged.  With no change since HEAD, signal a user-error and open
nothing.  The comments are saved under the key `git-working-copy'."
  (interactive)
  (gm/bagatelle-review--open-at-location
   (lambda ()
     (gm/bagatelle-review--review-git-diff
      "*hunk-notes git working copy*"
      '("diff" "--no-ext-diff" "HEAD" "--")
      "No changes since HEAD"
      :base-revision "HEAD"
      :target-revision "working-copy"
      :diff-id "git-working-copy"))))

(defun gm/bagatelle-review-file-since-head (file)
  "Review the changes to FILE since HEAD, staged and unstaged together.
Interactively, read FILE with the current buffer's file as the
default, or the file at point in a magit buffer.  The comments are
saved per file, under the key `git-file:FILE' with FILE relative to
the repository root, whatever way you spelled it.  They are separate
from the comments of the working-copy review."
  (interactive
   (let* ((root (or (ignore-errors (require 'magit) (magit-toplevel))
                    default-directory))
          ;; The current buffer's file is the likeliest pick; only
          ;; buffers without one (magit) fall back to the file at point.
          (default (or (buffer-file-name)
                       (ignore-errors (magit-file-at-point)))))
     (list (read-file-name "Review file since HEAD: "
                           (file-name-as-directory root)
                           (and default (expand-file-name default root))))))
  (require 'magit)                     ; magit-toplevel
  (let* ((root (or (magit-toplevel) (user-error "Not in a Git repository")))
         (rel (file-relative-name (expand-file-name file root) root)))
    (gm/bagatelle-review--review-git-diff
     (format "*hunk-notes git HEAD -- %s*" rel)
     (list "diff" "--no-ext-diff" "HEAD" "--" rel)
     (format "No changes to %s since HEAD" rel)
     :base-revision "HEAD"
     :target-revision "working-copy"
     :diff-id (format "git-file:%s" rel))))

(defun gm/bagatelle-review-unstaged ()
  "Review the unstaged changes (`git diff'), at the file and line at point.
The comments are saved under the key `git-unstaged'."
  (interactive)
  (gm/bagatelle-review--open-at-location
   (lambda ()
     (gm/bagatelle-review--review-git-diff
      "*hunk-notes git unstaged*"
      '("diff" "--no-ext-diff" "--")
      "No unstaged changes"
      :base-revision "index"
      :target-revision "working-copy"
      :diff-id "git-unstaged"))))

(defun gm/bagatelle-review-staged ()
  "Review the staged changes, at the file and line at point.
This is `git diff --cached'.  The comments are saved under the key
`git-staged'.  The key is `i' (for index) in the entry map, not
`s': where hunk-notes is on, its own `C-c , s' sends the review."
  (interactive)
  (gm/bagatelle-review--open-at-location
   (lambda ()
     (gm/bagatelle-review--review-git-diff
      "*hunk-notes git staged*"
      '("diff" "--no-ext-diff" "--cached" "--")
      "Nothing staged"
      :base-revision "HEAD"
      :target-revision "index"
      :diff-id "git-staged"))))

(defun gm/bagatelle-review-last-commit ()
  "Review the last commit (HEAD), at the file and line at point.
This is the review `hunk-notes-git-review-revision' opens for HEAD,
keyed by the full SHA of the commit."
  (interactive)
  (gm/bagatelle-review--review-commit "HEAD"))

(provide 'bagatelle--eca-diff-hl-hunk-notes)
;;; bagatelle--eca-diff-hl-hunk-notes.el ends here
