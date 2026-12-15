;;; bagatelle-review.el --- Review agent-made changes with diff-hl and hunk-notes, sent to ECA  -*- lexical-binding: t -*-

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

;; A tuning of diff-hl and of Arthur Heymans' hunk-notes
;; (https://github.com/ArthurHeymans/emacs-hunk-notes) for reviewing
;; the changes a coding agent made, and sending the review back to
;; the agent's ECA chat.  It is not a fork of either package: it calls
;; them, advises a few of their functions and binds keys in their maps.
;;
;; hunk-notes is not on a package archive; install it first (see the
;; README).  ECA (https://eca.dev) is needed only to send reviews to
;; an ECA chat.
;;
;; Loading this file sets everything up; there is no mode to turn on:
;;
;; - diff-hl: fringe bars in every file, kept current while an agent
;;   edits files behind open buffers (flydiff), click a bar to see its
;;   hunk, and hunk jumps that leave the window put the hunk at the top.
;;   Keys: C-x v s stages (in diff-hl buffers), C-x v r / C-x v R set
;;   the reference revision for the project / for every repository.
;; - hunk-notes: one storage key per commit (the full SHA, whatever
;;   the spelling), magit buffers keyed like the review commands, no
;;   review in diff-hl's hidden scratch buffer, reviews of the working
;;   copy, the unstaged and staged changes and the last commit that
;;   open on the line at point, each review sent to the ECA session
;;   that owns its repository, and two questions on every interactive
;;   send (include the diff?  clear the comments after?).
;;
;; The commands to start a review are in `gm/bagatelle-review-entry-map',
;; which this file does not bind globally.  The suggested binding is
;; the `C-c ,' prefix hunk-notes uses in its own buffers:
;;
;;   (keymap-global-set "C-c ," gm/bagatelle-review-entry-map)

;;; Code:

(require 'diff-hl)
(require 'diff-hl-flydiff)
(require 'diff-hl-show-hunk)
(require 'hunk-notes)
(require 'subr-x)

;; magit loads lazily, on the first review; eca and f only when a
;; review goes to ECA.
(defvar magit-buffer-diff-range)
(defvar magit-buffer-diff-typearg)
(defvar magit-buffer-diff-args)
(defvar magit-buffer-revision)
(defvar magit-range-re)
(defvar eca--sessions)
(defvar eca--session-id-cache)
(declare-function diff-hl-magit-post-refresh "diff-hl")
(declare-function magit-git-string "magit-git")
(declare-function magit-git-insert "magit-git")
(declare-function magit-toplevel "magit-git")
(declare-function magit-split-range "magit-git")
(declare-function magit-file-at-point "magit-diff")
(declare-function magit-file-relative-name "magit-git")
(declare-function magit-current-section "magit-section")
(declare-function magit-section-match "magit-section")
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

(defcustom gm/bagatelle-review-no-diff-note
  "The diff itself is not included.  In the comments below, \"old line N\" is line N of the file before the change and \"new line N\" is line N after it.  The base and target revisions above name the two sides when given (\"index\" is the staged version, \"working-copy\" the file on disk); with no base, \"before\" is the parent of the target."
  "Added to the prompt's instructions when the literal diff is left out.
The default is worded for every kind of review: staged, unstaged,
working copy, one commit (no base revision) and magit's own buffers
\(neither revision)."
  :type 'string)

;;; diff-hl

(defvar diff-hl-next-previous-hunk-auto-recenter)

(defun gm/bagatelle-review--diff-hl-hunk-to-top (fn &rest args)
  "Advice: after a jump off-screen, put point on the window's top line.
FN is `diff-hl-next-hunk' (which `diff-hl-previous-hunk' also calls),
ARGS its arguments.  With `scroll-conservatively' high, an off-screen
jump otherwise leaves point on the bottom line.  Replaces diff-hl's
own centering, enabled by `diff-hl-next-previous-hunk-auto-recenter'
\(nil when diff-hl itself calls this to find the current hunk, so it
does not scroll then)."
  (let ((wanted diff-hl-next-previous-hunk-auto-recenter))
    (let ((diff-hl-next-previous-hunk-auto-recenter nil))
      (apply fn args))
    (when (and wanted (not (pos-visible-in-window-p)))
      (recenter 0))))

;; Fringe bars in every file, kept current while an agent edits files
;; behind open buffers, and redrawn after magit commits or stages.
(global-diff-hl-mode)
(diff-hl-flydiff-mode)
;; Clicking a fringe bar pops up that hunk (C-x v * is the keyboard form).
(global-diff-hl-show-hunk-mouse-mode)
(add-hook 'magit-post-refresh-hook #'diff-hl-magit-post-refresh)
;; Hunk jumps (C-x v ] / [) that leave the window put the hunk at the top.
(setq diff-hl-next-previous-hunk-auto-recenter t)
(advice-add 'diff-hl-next-hunk :around #'gm/bagatelle-review--diff-hl-hunk-to-top)

;; Staging is the most used: C-x v s, over VC's `vc-create-tag'.
;; diff-hl's own C-x v S still works too.  In diff-hl's map, so only
;; where the hunks are.
(keymap-set diff-hl-command-map "s" #'diff-hl-stage-dwim)

;; What the fringe bars are measured against.  After an agent commits,
;; point the bars at the revision before the agent and they keep
;; showing its changes.  r for reference, capital R for every
;; repository, C-u to reset (diff-hl's own prefix-argument
;; convention; C-u C-u R also drops the per-project ones).  On VC's
;; prefix map, not diff-hl's, so they work from log-view and annotate
;; buffers too, defaulting to the revision at point.  They replace
;; `vc-retrieve-tag' and `vc-rename-file'.
(keymap-set vc-prefix-map "r" #'diff-hl-set-reference-rev-in-project)
(keymap-set vc-prefix-map "R" #'diff-hl-set-reference-rev)

;;; Entry points

;; The secondary entry points live one level down on `o': a single
;; file since HEAD, a git range and any diff buffer.
(defvar-keymap gm/bagatelle-review-entry-map
  :doc "Start a hunk-notes review.
Suggested binding: the `C-c ,' prefix hunk-notes uses in its own
buffers.  Inside a review buffer or a magit diff, where hunk-notes
is on, hunk-notes' own keys win over these."
  "w" #'gm/bagatelle-review-working-copy
  "u" #'gm/bagatelle-review-unstaged
  "i" #'gm/bagatelle-review-staged
  "h" #'gm/bagatelle-review-last-commit
  "r" #'hunk-notes-git-review-revision
  "m" #'gm/bagatelle-review-magit-current
  "o f" #'gm/bagatelle-review-file-since-head
  "o r" #'hunk-notes-git-review-range
  "o d" #'hunk-notes-current-diff-buffer)

;; In a review buffer (a diff-mode buffer), `hunk-notes-magit-review-current'
;; takes its diff-mode branch and re-keys the current buffer to
;; magit:<buffer-name>: the comments vanish from the buffer and the
;; old storage file is left behind.  The entry map's "m" and
;; hunk-notes' own C-c , m both go through this wrapper, which refuses
;; in review buffers.  From magit-status (no hunk-notes-mode there) it
;; still runs the real review.
(defun gm/bagatelle-review-magit-current ()
  "Start (or resume) a hunk-notes review for the magit buffer at point.
In a review buffer (a diff-mode buffer with hunk-notes already on)
signal an error instead: re-running the magit review would re-key
the current review to magit:<buffer-name> and lose its comments."
  (interactive)
  (if (and (derived-mode-p 'diff-mode) hunk-notes-mode)
      (user-error "%s" (substitute-command-keys
                        "Already in a review buffer: \\[gm/bagatelle-review-working-copy] reviews the working copy, \\[hunk-notes-git-review-revision] another revision"))
    (hunk-notes-magit-review-current)))

(keymap-set hunk-notes-mode-map "C-c , m" #'gm/bagatelle-review-magit-current)

;;; Storage keys

;; hunk-notes keys a review's storage by the revision as spelled:
;; git-revision:abc123, git-revision:<full-sha> and git-revision:HEAD
;; are up to three files for one commit, and HEAD or branch keys move
;; when the branch moves.  Every revision is resolved to its full SHA
;; before it reaches buffer names and diff-ids.  Comments saved under
;; other spellings stay in `hunk-notes-storage-directory', unread.
(defun gm/bagatelle-review-canonical-rev (rev)
  "Return the full SHA of the commit REV names, or REV when it names none.
`git rev-parse REV^{commit}' does the resolving, so a single storage
key covers every spelling of a commit: short SHA, branch, tag, HEAD.
A bogus revision, a missing git or a missing magit hands REV back
unchanged instead of signaling an error."
  (or (and rev
           (ignore-errors (require 'magit)) ; defines magit-git-string
           (ignore-errors
             (let ((sha (magit-git-string "rev-parse" (concat rev "^{commit}"))))
               (and (stringp sha) (not (string-empty-p sha)) sha))))
      rev))

(defun gm/bagatelle-review--canonicalize-revision (fn revision)
  "Advice: call FN on REVISION's full SHA.
FN is `hunk-notes-git-review-revision', which bakes its argument into
the buffer name and the diff-id."
  (funcall fn (gm/bagatelle-review-canonical-rev revision)))

(defun gm/bagatelle-review--canonicalize-range (fn base target)
  "Advice: call FN on the full SHAs of BASE and TARGET.
FN is `hunk-notes-git-review-range'."
  (funcall fn (gm/bagatelle-review-canonical-rev base)
           (gm/bagatelle-review-canonical-rev target)))

(advice-add 'hunk-notes-git-review-revision :around
            #'gm/bagatelle-review--canonicalize-revision)
(advice-add 'hunk-notes-git-review-range :around
            #'gm/bagatelle-review--canonicalize-range)

;; RET on a commit in magit opens magit's revision buffer, where
;; hunk-notes keys the review as "magit:<buffer-name>".  That key goes
;; stale when magit reuses the buffer for another commit, and it
;; differs from the "git-revision:<sha>" key the review commands use
;; for the same commit.  Wherever a git key can be derived, the
;; metadata is rewritten so both share one set of comments: a
;; single-revision buffer joins git-revision, an explicit X..Y diff
;; joins git-range, and a working-tree-vs-HEAD diff joins the
;; working-copy review.  Anything else (unstaged, staged, a diff
;; against another base) keeps hunk-notes' own magit:<buffer> key.
(defun gm/bagatelle-review--magit-git-metadata (plist)
  "Return git-keyed review metadata for this magit buffer, or nil.
PLIST is hunk-notes' inferred metadata; :repo-root and
:preserve-major-mode carry over so magit's buffer stays magit's.
Nil means no git key can be derived: keep PLIST as is."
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
  "Advice: key magit diff and revision buffers with the git storage keys.
FN is `hunk-notes--infer-auto-metadata' with its CONTEXT; call it,
then, when CONTEXT is magit and a git key can be derived here,
replace the magit:<buffer-name> metadata with the git-keyed
revision, range or working-copy metadata."
  (let ((plist (funcall fn context)))
    (if (and (eq context 'magit) (derived-mode-p 'magit-mode))
        (or (gm/bagatelle-review--magit-git-metadata plist) plist)
      plist)))

(advice-add 'hunk-notes--infer-auto-metadata :around
            #'gm/bagatelle-review--infer-auto-metadata-git-keys)

;;; Auto-enable

;; diff-hl's flydiff mode refreshes the fringe bars on an idle timer,
;; rendering every diff through the hidden " *diff-hl-diff*" buffer,
;; whose diff-mode call re-runs on each refresh.  A major-mode re-run
;; switches hunk-notes-mode off, so diff-mode-hook re-arms its
;; auto-enable there: without this guard nearly every auto-enable
;; happens in that buffer, each loading review storage and printing
;; the enable hint for a buffer nobody visits.  Only that one name is
;; skipped, not every buffer whose name starts with a space: diff-hl's
;; " *diff-hl-stage*" is shown for the user to edit, and the magit and
;; VC diff buffers stay annotatable.
(defun gm/bagatelle-review--skip-flydiff-scratch (fn)
  "Advice: do not auto-enable hunk-notes in diff-hl's flydiff scratch.
FN is `hunk-notes--maybe-auto-enable'.  \" *diff-hl-diff*\" is the
hidden buffer diff-hl renders fringes from; it is never displayed,
so a review there is dead weight."
  (unless (string= (buffer-name) " *diff-hl-diff*")
    (funcall fn)))

(advice-add 'hunk-notes--maybe-auto-enable :around
            #'gm/bagatelle-review--skip-flydiff-scratch)

;; hunk-notes registers its auto-enable on magit's mode hooks, which
;; run before magit sets the buffer's revision and range variables, so
;; the inferred metadata cannot see what the buffer shows.  The check
;; moves to `magit-refresh-buffer-hook', which runs once those are set
;; and the diff is inserted.  (`magit-setup-buffer-hook' also sees the
;; variables, but runs on the still-empty buffer: comments were
;; rendered against nothing, and the enable message arrived while the
;; buffer was being built, which once froze the display.)  Reusing a
;; buffer for another commit re-runs the major mode, which turns
;; hunk-notes-mode off, so the next refresh re-keys the review instead
;; of leaving the stale one.  Later refreshes (g) erase the overlays
;; with the text; they are rendered again.
(defun gm/bagatelle-review--magit-refresh ()
  "Enable hunk-notes in a freshly refreshed magit diff, or re-render it.
Only in the diff and revision modes whose mode hooks hunk-notes uses
itself; status, log and the other magit buffers stay plain."
  (when (derived-mode-p 'magit-diff-mode 'magit-revision-mode)
    (if hunk-notes-mode
        (hunk-notes-render-comments)
      (hunk-notes--maybe-auto-enable))))

(with-eval-after-load 'magit
  (remove-hook 'magit-diff-mode-hook #'hunk-notes--maybe-auto-enable)
  (remove-hook 'magit-revision-mode-hook #'hunk-notes--maybe-auto-enable)
  (add-hook 'magit-refresh-buffer-hook #'gm/bagatelle-review--magit-refresh))

;;; Sending to ECA

;; `eca-chat-send-prompt' sends to the last-touched chat of
;; `(eca-session)' in the sending buffer.  That session comes from the
;; buffer's sticky `eca--session-id-cache' or, failing it, from the
;; buffer's file or `default-directory': nothing about the repository
;; under review.  A stale cache in a reused review buffer, or a
;; `default-directory' in another checkout, would send the review to
;; the wrong chat.  So the session is resolved from the reviewed
;; repository (hunk-notes' :repo-root, else the buffer's git toplevel)
;; and pinned buffer-locally before the chat opens and before
;; hunk-notes' own `eca-chat-send-prompt' reads `(eca-session)'.  When
;; each git worktree is its own ECA session, the most specific
;; workspace folder containing the root wins, so a worktree nested
;; under its main checkout picks its own session.  No owning session
;; is an error, not a guess.
(defun gm/bagatelle-review--review-root ()
  "Return the root of the repository this buffer reviews.
hunk-notes' :repo-root when the review recorded one, else the git
toplevel of the buffer's file or `default-directory', else that
directory itself."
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
  "Return the ECA session whose workspace folder most closely owns ROOT.
A folder owns ROOT when it is ROOT or one of its ancestors; among
owners across all sessions the longest folder wins.  Nil if none."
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
  "Pin this review buffer to the ECA session owning the reviewed repo.
Set `eca--session-id-cache' buffer-locally, overriding any stale
value, so `(eca-session)' here answers that session.  Return it;
signal a user-error when no session owns the repository."
  (let* ((root (gm/bagatelle-review--review-root))
         (session (gm/bagatelle-review--eca-session-for-root root)))
    (unless session
      (user-error "No ECA session owns %s; start one there first (M-x eca)"
                  (abbreviate-file-name root)))
    (setq-local eca--session-id-cache (eca--session-id session))
    session))

(defun gm/bagatelle-review-ensure-eca-chat (agent _prompt)
  "Before a review goes to AGENT eca, pin its session and open its chat.
The session is the one owning the reviewed repository (see
`gm/bagatelle-review-pin-eca-session'); pinning first makes
hunk-notes' `eca-chat-send-prompt' send to that session's chat too.
Meant for `hunk-notes-before-send-functions'."
  (when (and (eq agent 'eca) (require 'eca nil t))
    (let ((session (gm/bagatelle-review-pin-eca-session)))
      (ignore-errors (eca-chat-open session)))))

(add-hook 'hunk-notes-before-send-functions #'gm/bagatelle-review-ensure-eca-chat)

;; `hunk-notes-send-prompt-to-agent' works on whichever review buffer
;; is current, so several live reviews mean visiting each one to send
;; it.  `gm/bagatelle-review-send-all-to-eca' sends them all at once.
;; Each review stays its own prompt (metadata, commented hunks,
;; comments) and lands as its own message in the session owning that
;; review's repository.  Reviews with no comments are skipped, and a
;; single failure (no ECA session owns that review's repository, say)
;; is reported at the end instead of stopping the rest.
(defun gm/bagatelle-review-buffers ()
  "Return every live review buffer carrying at least one comment."
  (let (buffers)
    (dolist (buf (buffer-list))
      (when (and (buffer-local-value 'hunk-notes-mode buf)
                 (buffer-local-value 'hunk-notes-comments buf))
        (push buf buffers)))
    (nreverse buffers)))

(defun gm/bagatelle-review-send-all-to-eca ()
  "Send every open hunk-notes review's comments to its ECA chat.
Each review becomes its own prompt, metadata and diff hunks included,
sent to the session owning its repository (see
`gm/bagatelle-review-ensure-eca-chat'): what sending from that buffer
would send.  Reviews without comments are skipped.  Failures are
reported at the end instead of stopping the rest."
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

;;; Send options and clearing

;; Sending is one round of a loop: comment, send, the agent fixes,
;; review the next diff.  hunk-notes keeps comments after a send, and
;; its key for the staged, unstaged and working-copy diffs never
;; changes, so earlier rounds pile up under it.  So every interactive
;; send (after the agent is chosen) also asks whether to include the
;; literal diff and whether to clear the comments once sent.  The
;; batch send above calls non-interactively and asks nothing.
(defvar hunk-notes-prompt-diff-scope)    ; let-bound below; keep it dynamic
(defvar hunk-notes-prompt-response-format)
(defvar hunk-notes-storage-directory)
(defvar hunk-notes-comments)

(defun gm/bagatelle-review--read-saved-review (file)
  "Return (METADATA . COMMENT-COUNT) read from review FILE, or nil.
Nil when FILE is unreadable or not shaped like a saved review."
  (ignore-errors
    (let ((data (with-temp-buffer
                  (insert-file-contents file)
                  (goto-char (point-min))
                  (read (current-buffer)))))
      (cons (cdr (assq 'metadata data))
            (length (cdr (assq 'comments data)))))))

(defun gm/bagatelle-review--saved-reviews ()
  "Return an alist (LABEL . FILE) of saved reviews that have comments.
LABEL names the repository, the diff and the comment count, plus the
start of the file name when another review would read the same."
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
  "Drop every comment saved under review FILE, and in any live buffer on it.
Live review buffers keyed to FILE are emptied and re-rendered; FILE
itself is deleted, so the next review under that key starts clean."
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
  "Clear every comment saved under one review key, after confirming.
Choose among the saved reviews that have comments, defaulting to the
current buffer's review.  For when you sent without clearing and the
agent's fixes are now in."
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
  "Advice: ask about the diff and about clearing, then send.
FN is `hunk-notes-send-prompt-to-agent' and AGENT its argument.
Only interactive sends ask; the answers are not remembered.  The
comments are cleared only after FN returns, so a failed send keeps
them.  That is when FN returns, not when the agent has the prompt:
ECA delivers asynchronously, and `copy' and `buffer' submit nothing."
  (if (not (called-interactively-p 'any))
      (funcall fn agent)
    (let* ((with-diff (y-or-n-p "Include the literal diff in the prompt? "))
           (clear (y-or-n-p "Clear the comments after sending? "))
           (review (current-buffer))
           (file (hunk-notes-storage-file))
           (hunk-notes-prompt-diff-scope
            (cond ((not with-diff) 'none)
                  ((eq hunk-notes-prompt-diff-scope 'none) 'commented-hunks)
                  (t hunk-notes-prompt-diff-scope)))
           (hunk-notes-prompt-response-format
            (if with-diff
                hunk-notes-prompt-response-format
              (concat hunk-notes-prompt-response-format
                      "\n\n" gm/bagatelle-review-no-diff-note))))
      (funcall fn agent)
      (when clear
        (with-current-buffer review
          (gm/bagatelle-review--clear-key file))))))

(advice-add 'hunk-notes-send-prompt-to-agent :around
            #'gm/bagatelle-review--send-with-options)

;;; Reviews of the working copy, unstaged, staged and the last commit

(defun gm/bagatelle-review--git-output (&rest args)
  "Return the output of `git ARGS' run in `default-directory'."
  (require 'magit)                     ; magit-git-insert
  (with-temp-buffer
    (apply #'magit-git-insert args)
    (buffer-string)))

(defun gm/bagatelle-review--has-hunk-p (diff)
  "Return non-nil when the DIFF text has at least one hunk."
  (string-match-p "^@@" diff))

(defun gm/bagatelle-review-working-copy ()
  "Review the working copy against HEAD with `git diff HEAD'.
Staged and unstaged changes appear together, unlike
`hunk-notes-git-review-working-copy' (plain `git diff', which
skips what is staged).  Metadata mirrors the per-file reviews
\(base HEAD, target working-copy), so the prompt shows the same
HEAD-to-worktree relation; storage stays on one key,
`git-working-copy'.  A clean working copy signals an error and
opens nothing.  Opens on the file and line at point."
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
  "Open a hunk-notes review of FILE's changes since HEAD.
Interactive use reads FILE relative to the repository root,
defaulting to the current buffer's file, or in a buffer visiting
no file (magit) to the file at point.  Whatever spelling comes in
is normalized to that relative name, so the buffer and its comment
storage stay stable per file (`git-file:FILE').  Staged and
unstaged changes to FILE appear together, like the working-copy
review (`git diff HEAD') narrowed to FILE; the storage stays
separate from the working-copy review's (`git-working-copy')."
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

(defun gm/bagatelle-review--require-commit-patches (rev)
  "Signal a user-error unless REV's patch has at least one hunk.
`git show --format=fuller --stat --patch' emits no patch for merge
and empty commits, so reviewing one would pop up a buffer holding
only the commit message.  Check `git show --format= --patch'
for a hunk header before anything opens."
  (unless (gm/bagatelle-review--has-hunk-p
           (gm/bagatelle-review--git-output "show" "--format=" "--patch" rev))
    (user-error "No changes to review in %s" rev)))

;; The unstaged changes (`git diff'), the staged ones (`git diff
;; --cached') and the last commit (HEAD), each in its own review
;; buffer.  Each opens on the file point was on (in a magit buffer, or
;; the file a buffer visits) and on the same line number when point
;; was in a magit hunk or a file.  Review buffers rather than magit's
;; own diff buffers: magit's share one diff-id ("magit:<buffer-name>")
;; for whatever they show, while these keep stable storage keys:
;; git-unstaged, git-staged, git-revision:<full-sha>.  The entry map
;; puts staged on i (for index), not s: in review buffers and magit
;; diffs, hunk-notes' own C-c , s (send) wins.
(defun gm/bagatelle-review--magit-location ()
  "Return (FILE LINE) for point in a magit buffer, or nil off a file.
LINE is the new-side line number when point is in a hunk, else nil."
  (when-let* ((file (magit-file-at-point)))
    (let ((section (magit-current-section)))
      (list file (and (magit-section-match 'hunk section)
                      (magit-diff-hunk-line section nil))))))

(defun gm/bagatelle-review--file-location ()
  "Return (FILE LINE) for the file this buffer shows, or nil.
`magit-file-relative-name' also covers indirect buffers and magit
blob buffers; LINE counts from the start of the file, ignoring any
narrowing."
  (when-let* ((file (magit-file-relative-name)))
    (list file (line-number-at-pos nil t))))

(defun gm/bagatelle-review--location-at-point ()
  "Return (FILE LINE) for point, or nil when point is on no file.
FILE is relative to the repository root; LINE may be nil.  See
`gm/bagatelle-review--magit-location' and
`gm/bagatelle-review--file-location'."
  (require 'magit)                     ; magit-file-at-point etc.
  (if (derived-mode-p 'magit-mode)
      (gm/bagatelle-review--magit-location)
    (gm/bagatelle-review--file-location)))

(defun gm/bagatelle-review--diff-file-bounds (file)
  "Return (START . END) of FILE's part of this buffer's diff, or nil.
START is its `diff --git' line, END the next one or `point-max'.
Names git quotes (non-ASCII, tab, quote, backslash) are not
unquoted, so they are not found."
  (save-excursion
    (goto-char (point-min))
    (when (re-search-forward
           (concat "^diff --git a/.* b/" (regexp-quote file) "$") nil t)
      (cons (pos-bol)
            (if (re-search-forward "^diff --git " nil t)
                (pos-bol)
              (point-max))))))

(defun gm/bagatelle-review--hunk-line-position (line end)
  "Return the first diff line before END whose new-side number is >= LINE.
Scan the hunks from point; removed lines have no new-side number,
so they are skipped.  Nil when every hunk ends before LINE."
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
  "Return where FILE's LINE is in this buffer's unified diff, or nil.
The first non-removed line of FILE whose new-side number is at
least LINE; FILE's `diff --git' header when LINE is nil or past
its hunks.  Nil when FILE is not in the diff."
  (when-let* ((bounds (gm/bagatelle-review--diff-file-bounds file)))
    (or (and line
             (save-excursion
               (goto-char (car bounds))
               (gm/bagatelle-review--hunk-line-position line (cdr bounds))))
        (car bounds))))

(defun gm/bagatelle-review--open-at-location (open)
  "Call OPEN, then go to the file and line at point in its buffer.
See `gm/bagatelle-review--location-at-point'.  OPEN opens a review
buffer and returns it.  Point stays at the top when the file is not
in that diff."
  (pcase-let* ((`(,file ,line) (gm/bagatelle-review--location-at-point))
               (buf (funcall open)))
    (with-current-buffer buf
      (goto-char (or (and file (gm/bagatelle-review--diff-position file line))
                     (point-min))))
    buf))

(defun gm/bagatelle-review--review-git-diff (name args empty-message &rest metadata)
  "Review the output of `git ARGS' in review buffer NAME.
Signal a user-error with EMPTY-MESSAGE when it has no hunk, before
any buffer opens.  METADATA goes to `hunk-notes-open-diff-buffer'
along with the repository root."
  (require 'magit)                     ; magit-toplevel
  (let* ((root (magit-toplevel))
         (default-directory (or root (user-error "Not in a Git repository")))
         (diff (apply #'gm/bagatelle-review--git-output args)))
    (unless (gm/bagatelle-review--has-hunk-p diff)
      (user-error "%s" empty-message))
    (apply #'hunk-notes-open-diff-buffer name diff
           :repo-root root :backend 'git metadata)))

(defun gm/bagatelle-review-unstaged ()
  "Review the unstaged changes (`git diff'), at the file and line at point."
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
  "Review the staged changes (`git diff --cached'), at the file and line at point."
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
The same review as `hunk-notes-git-review-revision' on HEAD: keyed
by HEAD's full SHA."
  (interactive)
  (gm/bagatelle-review--open-at-location
   (lambda ()
     (gm/bagatelle-review--require-commit-patches "HEAD")
     (hunk-notes-git-review-revision "HEAD"))))

(provide 'bagatelle-review)
;;; bagatelle-review.el ends here
