# bagatelle--eca-diff-hl-hunk-notes

A *bagatelle* is a short, light piece of music, often a variation on
someone else's tune. This repo is one: my tuning of tools that already
exist, here [ECA], [diff-hl] and [hunk-notes]. The part of the name
after `--` says which tools it touches. It is not an official repo of
any of them, and it does not re-implement them.

It is for reviewing what a coding agent changed without leaving Emacs:
you see the changed lines, you comment on the diff, and the comments go
back to the agent's chat.

## The tools

- [ECA] (Editor Code Assistant) runs a coding agent in a chat buffer
  inside Emacs. One ECA session works in one project folder.
- [diff-hl] marks the lines that changed since the last commit with
  colored bars in the fringe of the file's buffer. It can jump between
  the changed hunks, show one, revert one and stage one.
- [hunk-notes], by Arthur Heymans, lets you write comments on the lines
  of a diff, and builds one Markdown prompt from them to send to an
  agent. All the commenting, saving and prompt building is its work.
- [magit], the git interface, is not in the name but is used throughout:
  reviews start from its buffers, and it runs git.

This package does not fork any of them and copies none of their code.
It calls them, advises a few of their functions and binds keys in their
maps.

## What this tunes

How the tools work together, which they do not do out of the box:

- **A review goes to the right ECA chat.** hunk-notes sends a review to
  the chat ECA picks for the review buffer, which can be the chat of
  another checkout. Here each review goes to the session that works in
  the reviewed repository. A git worktree nested in its main checkout
  gets its own session. With no such session the send stops with an
  error; it is not sent to a guessed chat.
- **All open reviews go in one command.** `gm/bagatelle-review-send-all-to-eca`
  sends every open review that has comments, each as its own message to
  its own session.
- **`C-c , m` reviews what point is on in magit**: a file or hunk under
  Staged or Unstaged changes, or a commit. See the key table.
- **Magit's diff buffers and the review buffers share comments.** A
  comment you make in the revision buffer magit opens with RET on a
  commit shows in that commit's review buffer, and the reverse. The
  same holds for a range `X..Y` and for the working tree against HEAD.
  Out of the box, hunk-notes saves a magit buffer's comments under the
  buffer's name, apart from the rest.
- **A review opens where you were.** The review commands open on the
  file and line at point: the file you are visiting (for example on a
  diff-hl bar), or the file or hunk at point in magit.
- **hunk-notes turns on in magit at the right time.** It waits until
  magit has drawn the buffer, so the comments are drawn on the diff and
  follow the buffer when magit reuses it for another commit.
- **hunk-notes stays out of diff-hl's way.** diff-hl redraws its bars
  through a hidden diff buffer. hunk-notes would start a review there
  at each redraw; here it does not.
- **The bars follow magit.** They are redrawn after magit stages or
  commits.

## Tuning single packages

diff-hl alone:

- The bars are on in every file, and stay current while an agent edits
  files behind open buffers (flydiff). A click on a bar shows its hunk.
- A jump to a hunk that is off-screen puts it at the top of the window.
- `C-x v s` stages the hunk at point. `C-x v r` sets the revision the
  bars compare against, for example the one before the agent's commits.
- The bars are solid and bright: green, red and purple.

hunk-notes alone:

- One set of comments per commit, whatever you call it: a short SHA, a
  branch, `HEAD` and the full SHA all reach the same review.
- Reviews of the working copy (staged and unstaged together), the
  unstaged changes, the staged changes, the last commit, and one file
  since HEAD. A commit that changes no line is refused.
- Every send asks two questions: include the literal diff? clear the
  comments once sent? `gm/bagatelle-review-clear` clears a saved review
  later.
- Diff buffers, magit's included, start annotatable. ECA is the default
  agent, and the prompt is submitted in the chat, not only inserted.
- The comments are light blue.

## Requirements

- Emacs 29.1 or newer, and `git`.
- [diff-hl] 1.10.0 or newer and [magit] 4.0 or newer. The package
  declares both, so installing it installs them.
- [hunk-notes]. It is not on a package archive: the block below
  installs it from its git repo.
- [ECA]: the `eca` package, and the ECA server, which the package
  downloads on first use. Without ECA everything else works, and
  hunk-notes' other agents (copy, buffer, shell) still send.

## Install

```elisp
(use-package diff-hl
  :demand t)

(use-package eca
  :defer t)

(use-package hunk-notes
  :vc (:url "https://github.com/ArthurHeymans/emacs-hunk-notes" :rev :newest)
  :demand t)

(use-package bagatelle--eca-diff-hl-hunk-notes
  :vc (:url "https://github.com/gmarceau/emacs-bagatelle--eca-diff-hl-hunk-notes"
       :branch "initial-import" :rev :newest)
  :demand t
  :after (diff-hl hunk-notes))
```

This is my own setup, as it is in my dotfiles. The code is on the
`initial-import` branch for now, hence `:branch`.

Loading the package sets everything up. There is no mode to turn on and
nothing else to configure: it turns on `global-diff-hl-mode`,
`diff-hl-flydiff-mode` and `global-diff-hl-show-hunk-mouse-mode`, adds
its advice, binds the keys below and sets the defaults listed under
[What the package sets for you](#what-the-package-sets-for-you).

## Commands and keys

### diff-hl

| Key | Command |
|---|---|
| `C-x v ]` / `C-x v [` | next / previous changed hunk (diff-hl's own); a jump off-screen puts the hunk at the top of the window |
| `C-x v *` | popup of the hunk at point (diff-hl's own), or click a fringe bar |
| `C-x v s` | stage the hunk at point (`diff-hl-stage-dwim`; it replaces `vc-create-tag` in buffers with diff-hl bars) |
| `C-x v r` / `C-u C-x v r` | set / reset the reference revision in this project (replaces `vc-retrieve-tag`) |
| `C-x v R` / `C-u C-x v R` | set / reset it for every repository (replaces `vc-rename-file`) |

From a log-view or annotate buffer, `C-x v r` defaults to the revision
at point.

### Starting a review (`C-c ,`)

The package binds `C-c ,` to `gm/bagatelle-review-entry-map`. It is the
prefix hunk-notes uses in its own buffers, so the two line up.

| Key | Command |
|---|---|
| `C-c , w` | `gm/bagatelle-review-working-copy`: all changes since HEAD, staged and unstaged together |
| `C-c , u` | `gm/bagatelle-review-unstaged`: `git diff` |
| `C-c , i` | `gm/bagatelle-review-staged`: `git diff --cached` (**i**ndex) |
| `C-c , h` | `gm/bagatelle-review-last-commit`: the HEAD commit |
| `C-c , r` | `hunk-notes-git-review-revision`: any revision |
| `C-c , m` | `gm/bagatelle-review-magit-current`: what point is on in magit (see below) |
| `C-c , o f` | `gm/bagatelle-review-file-since-head`: one file since HEAD |
| `C-c , o r` | `hunk-notes-git-review-range`: a range `base..target` |
| `C-c , o d` | `hunk-notes-current-diff-buffer`: the diff buffer you are in |

`w`, `u`, `i` and `h` open at the file and line at point: a file or
hunk in magit, or the file you are visiting.

`C-c , m` looks at what point is on in a magit buffer:

| Point is on | It opens |
|---|---|
| a file or hunk under Unstaged changes | the unstaged review (the one `C-c , u` opens), at that file and line |
| a file or hunk under Staged changes | the staged review (the one `C-c , i` opens), at that file and line |
| the Unstaged changes or Staged changes heading | that review, at the top |
| a commit (log, refs, recent commits), or a file or hunk shown inside a commit | the review of that commit, at the file at point if there is one |
| anything in a magit diff or revision buffer | hunk-notes in that same buffer; point stays |
| an untracked file | nothing: an error tells you to stage it first |
| anything else | nothing: an error says what it can review |

In a review buffer it refuses: the buffer already has its review.

Inside a review buffer or a magit diff, hunk-notes' own `C-c ,` keys
win (`C-c , s` sends, `C-c , c` comments, `C-c , ?` shows its menu).
That is why staged is on `i`, not `s`.

### Other commands

- `gm/bagatelle-review-send-all-to-eca`: send every open review that has
  comments, each as its own prompt to its own session.
- `gm/bagatelle-review-clear`: pick a saved review and delete its
  comments.

### Option

- `gm/bagatelle-review-no-diff-note`: the text added to the prompt when
  you send it without the literal diff. It tells the agent how to read
  "old line N" and "new line N".

## Where the comments are saved

hunk-notes saves each review in `hunk-notes-storage-directory`
(`~/.emacs.d/hunk-notes/reviews/` by default), in a file named from the
repository, the two revisions and a review key. The keys this package
uses are: `git-working-copy`, `git-unstaged`, `git-staged`,
`git-file:<file>`, `git-revision:<full-sha>` and
`git-range:<base>..<target>`. A comment made in one review does not show
in another.

## What the package sets for you

These are my choices, set as defaults when the package loads. For the
options and the faces, a value you set yourself with Customize wins.

- `C-c ,` is bound to the entry map.
- `hunk-notes-auto-enable-in-diff-buffers` is `t`,
  `hunk-notes-default-agent` is `eca` and
  `hunk-notes-auto-submit-to-agent` is `t`.
- The faces `diff-hl-insert`, `diff-hl-delete` and `diff-hl-change` are
  solid `#50fa7b`, `#ff5555` and `#bd93f9`, chosen for a dark
  background.
- The faces `hunk-notes-comment-face`, `hunk-notes-comment-id-face` and
  `hunk-notes-comment-line-face` are light blue (`#d9ecff`, `#a9d1f5`).

## Left to your own config

- If you use flycheck, set `flycheck-indication-mode` to `right-fringe`.
  It leaves the left fringe to diff-hl. It is another package's option,
  so this package does not touch it.
- In org-mode buffers, `C-c ,` is org's `org-priority`, so the review
  keys do not work there. Unbind it in `org-mode-map` if you want them.

## Tests

From the repository root:

```sh
emacs -Q --batch -l bagatelle--eca-diff-hl-hunk-notes-test.el -f ert-run-tests-batch-and-exit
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
