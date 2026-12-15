# emacs-bagatelle--eca-diff-hl-hunk-notes

A *bagatelle* is a short, light piece of music, often a variation on
someone else's tune. This repo is one: my tuning of tools that already
exist, here [ECA], [diff-hl] and [hunk-notes]. The part of the name
after `--` says which tools it touches. It is not an official repo of
any of them, and it does not re-implement them.

It is for reviewing what a coding agent changed without leaving Emacs.
diff-hl marks the changed lines with fringe bars in the file itself.
[hunk-notes], by Arthur Heymans, lets you write inline comments on a
diff (magit's included) and sends them to the agent as one Markdown
prompt. This package does not fork hunk-notes and copies none of its
code: it calls hunk-notes, advises a few of its functions and binds
keys in its map. All the commenting, storing and prompt building is
hunk-notes' own work.

What it adds, in short:

- diff-hl bars in every file, kept current while an agent edits files
  behind open buffers. Click a bar to see its hunk. `C-x v s` stages
  the hunk at point. `C-x v r` points the bars at a revision, for
  example the one before the agent's commits.
- Review commands that open on the file and line you are on: the
  working copy, the unstaged changes, the staged changes, the last
  commit, one file since HEAD.
- One set of comments per commit, whatever you call it: a short SHA, a
  branch, `HEAD` and the full SHA all reach the same review. RET on a
  commit in magit shares it too.
- Each review goes to the ECA chat of the session that owns its
  repository, even from a git worktree nested in its main checkout.
  `M-x gm/bagatelle-review-send-all-to-eca` sends every open review at
  once.
- Every send asks two questions: include the literal diff? clear the
  comments once sent? `M-x gm/bagatelle-review-clear` clears a saved
  review later.

## Requirements

- Emacs 29.1 or newer.
- [diff-hl] 1.10.0 or newer (GNU ELPA) and [magit] 4.0 or newer.
- [hunk-notes]. It is not on a package archive: install it from its git
  repo first (see below).
- [ECA], only to send reviews to an ECA chat. Without it, everything
  else works, and hunk-notes' other agents (copy, buffer, shell) still
  send.

## Install

```elisp
(use-package hunk-notes
  :vc (:url "https://github.com/ArthurHeymans/emacs-hunk-notes" :rev :newest)
  :demand t)

(use-package bagatelle-review
  :vc (:url "https://github.com/gmarceau/emacs-bagatelle--eca-diff-hl-hunk-notes"
       :rev :newest)
  :demand t
  :after hunk-notes
  :config
  (keymap-global-set "C-c ," gm/bagatelle-review-entry-map))
```

Loading the package sets everything up. There is no mode to turn on:
it turns on `global-diff-hl-mode`, `diff-hl-flydiff-mode` and
`global-diff-hl-show-hunk-mouse-mode`, adds its advice and binds the
keys below. The only key it leaves to you is the prefix for the review
commands. `C-c ,` is the prefix hunk-notes uses in its own buffers, so
the two line up; any other key works too.

## Commands and keys

### diff-hl (set by the package)

| Key | Command |
|---|---|
| `C-x v ]` / `C-x v [` | next / previous changed hunk (diff-hl's own); a jump off-screen puts the hunk at the top of the window |
| `C-x v *` | popup of the hunk at point (diff-hl's own), or click a fringe bar |
| `C-x v s` | stage the hunk at point (`diff-hl-stage-dwim`; it replaces `vc-create-tag` in diff-hl buffers) |
| `C-x v r` / `C-u C-x v r` | set / reset the reference revision in this project (replaces `vc-retrieve-tag`) |
| `C-x v R` / `C-u C-x v R` | set / reset it for every repository (replaces `vc-rename-file`) |

From a log-view or annotate buffer, `C-x v r` defaults to the revision
at point.

### Starting a review (`gm/bagatelle-review-entry-map`, on `C-c ,` above)

| Key | Command |
|---|---|
| `C-c , w` | `gm/bagatelle-review-working-copy`: all changes since HEAD, staged and unstaged together |
| `C-c , u` | `gm/bagatelle-review-unstaged`: `git diff` |
| `C-c , i` | `gm/bagatelle-review-staged`: `git diff --cached` (**i**ndex) |
| `C-c , h` | `gm/bagatelle-review-last-commit`: the HEAD commit |
| `C-c , r` | `hunk-notes-git-review-revision`: any revision |
| `C-c , m` | `gm/bagatelle-review-magit-current`: the magit buffer at point; refuses inside a review buffer, where it would lose the comments |
| `C-c , o f` | `gm/bagatelle-review-file-since-head`: one file since HEAD |
| `C-c , o r` | `hunk-notes-git-review-range`: a range `base..target` |
| `C-c , o d` | `hunk-notes-current-diff-buffer`: the diff buffer you are in |

`w`, `u`, `i` and `h` open at the file and line at point: a file or
hunk in magit, or the file you are visiting. Inside a review buffer or
a magit diff, hunk-notes' own `C-c ,` keys win (`C-c , s` sends,
`C-c , c` comments, `C-c , ?` shows its menu); that is why staged is on
`i`, not `s`.

### Other commands

- `gm/bagatelle-review-send-all-to-eca`: send every open review that has
  comments, each as its own prompt to its own session.
- `gm/bagatelle-review-clear`: pick a saved review and delete its
  comments.

### Option

- `gm/bagatelle-review-no-diff-note`: the text added to the prompt when
  you send it without the literal diff, telling the agent how to read
  "old line N" and "new line N".

## Where the comments are saved

hunk-notes saves each review in `hunk-notes-storage-directory`
(`~/.emacs.d/hunk-notes/reviews/` by default), in a file named from the
repository, the two revisions and a review key. The keys this package
uses are: `git-working-copy`, `git-unstaged`, `git-staged`,
`git-file:<file>`, `git-revision:<full-sha>` and
`git-range:<base>..<target>`. A comment made in one review does not show
in another.

## Left to your own config

- The `C-c ,` binding of the entry map (see Install).
- The colors of the diff-hl bars. diff-hl's defaults are faint on a dark
  background. To get solid bars, set both the foreground (the outline)
  and the background (the fill) of `diff-hl-insert`, `diff-hl-delete`
  and `diff-hl-change`, for example:

  ```elisp
  (custom-set-faces
   '(diff-hl-insert ((t (:foreground "#50fa7b" :background "#50fa7b"))))
   '(diff-hl-delete ((t (:foreground "#ff5555" :background "#ff5555"))))
   '(diff-hl-change ((t (:foreground "#bd93f9" :background "#bd93f9")))))
  ```

- hunk-notes' own options: `hunk-notes-auto-enable-in-diff-buffers`
  (make magit and other diff buffers annotatable),
  `hunk-notes-default-agent` (set it to `eca` to make ECA the default
  for `C-c , s`), `hunk-notes-auto-submit-to-agent` (submit the prompt
  in the chat instead of only inserting it) and its faces.
- If you use flycheck, `flycheck-indication-mode` set to `right-fringe`
  leaves the left fringe to diff-hl.

## Tests

From the repository root:

```sh
emacs -Q --batch -l bagatelle-review-test.el -f ert-run-tests-batch-and-exit
```

The tests use your installed diff-hl, magit and hunk-notes
(`package-initialize`), and need `git`. Each test works in its own
temporary repository. The ECA tests are skipped when eca is not
installed; they use fake sessions and send nothing.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).

[ECA]: https://eca.dev
[diff-hl]: https://github.com/dgutov/diff-hl
[hunk-notes]: https://github.com/ArthurHeymans/emacs-hunk-notes
[magit]: https://magit.vc
