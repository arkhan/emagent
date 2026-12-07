# emagent

emagent lets you chat with coding agents in Emacs Org buffers. It uses
[Agent Client Protocol](https://agentclientprotocol.com) (ACP) v1 and
has been tested with Claude, Codex, and Antigravity. Replies stream as
Org, with foldable tool calls and permission requests you can answer
from Emacs.

Follow the [tutorial](TUTORIAL.md) for a first chat, or use the
[user manual](docs/emagent.org) to look up commands and settings.

Watch the narrated video walkthrough (4 min 53 sec, with on-screen
captions). Build a Python game with Claude, review and fix it with Codex,
and write its guide with Antigravity, all from Emacs.

https://github.com/user-attachments/assets/98a63cdd-e248-4a5d-b354-9693b80eb51b

[Download the video](docs/media/beacon-run-narrated.mp4).

## Install

You can run emagent directly from GitHub. You need Emacs 29.1 or later
and an [ACP agent](#agents). Copy the HTTPS clone URL from the
repository's **Code** menu and use it in place of `REPOSITORY_URL`:

```sh
mkdir -p ~/src
git clone REPOSITORY_URL ~/src/emacs-emagent
```

Add these lines to your Emacs init file. Adjust the paths if you
cloned elsewhere:

```elisp
(add-to-list 'load-path "~/src/emacs-emagent/emagent-acp-client")
(add-to-list 'load-path "~/src/emacs-emagent/emagent")
(require 'emagent)
```

You can also add key bindings. These lines are optional:

```elisp
;; C-c a a opens a chat, C-c a p the project chat, C-c a l the sessions.
(keymap-global-set "C-c a" emagent-command-map)
;; C-x p a opens the project chat; C-x p p offers "Agent".
(emagent-project-mode 1)
```

`M-x customize-group RET emagent` lists the options. Keys are not
options; rebind the keys of a chat buffer with `keymap-set` on
`emagent-mode-map`.

Restart Emacs or evaluate the forms, then run `M-x emagent` from a
project buffer. The [user manual](docs/emagent.org) also shows how to
install the two packages with `package-vc-install`.

## Agents

`emagent-agents` lists the agents that `M-x emagent` can start. Each agent
runs as its own process. Log in with the agent's own tools before the
first chat.

| Name | Command | Setup |
|---|---|---|
| Claude | `npx -y @agentclientprotocol/claude-agent-acp` | Node.js, and a Claude Code login. |
| Codex | `npx -y @agentclientprotocol/codex-acp` | Node.js, and a Codex login, or a login method that emagent offers. |
| Antigravity | `agy acp` | agy 1.5.23 or later; log in with `agy acp --login`. |

If the agent answers `session/new` with "authentication required", emagent
offers the login methods that the agent advertises.

To add an agent, or to change a command, customize `emagent-agents`:

```elisp
(add-to-list 'emagent-agents
             '("My agent" :command ("my-agent" "--acp")
               :environment ("MY_AGENT_MODE=strict")))
```

## Use

`M-x emagent` opens the chat of the current project, or returns to it.
Type after the `❯` prompt and press `RET` or `C-c C-c` to send.
Use `C-j` to add a line. Set `emagent-send-on-return` to nil if you
prefer `RET` to add a line.

The chat is an Org buffer. Fold sections with `TAB`, search with
`C-s`, or jump to a turn with `M-x imenu`. The transcript is read-only.
Use `C-c C-e` to make an editable Org copy.

Use `C-M-i` or `M-x completion-at-point` after `/` at the start of a
prompt or after a partial `@path`. Emacs handles completion, so tools
like Corfu can display candidates in the prompt and Vertico can display
minibuffer pickers. Both are optional. An `@path` attaches a file
relative to the session directory. Use `C-c C-a` for paths with spaces.
Automatic attachments skip sensitive files and files outside the session
roots.

| Command | Action |
|---|---|
| `M-x emagent` | Show the chat of the project, or start one. `C-u` asks for the agent and the directory and starts a new chat; `C-u C-u` also starts a new agent process. |
| `C-x p a` | Show the chat of the current project. It needs `emagent-project-mode`. In `C-x p p`, choose a project and press `a` for its chat. `C-u` starts another chat, for example with a second agent. See the tutorial on [projects](TUTORIAL.md#6-work-across-projects) and [several chats in one project](TUTORIAL.md#7-run-several-chats-in-one-project). |
| `M-x emagent-list-sessions` | A status buffer of every live session, grouped by project: state, permissions, tool calls, changed files. |
| `C-c C-g` in a chat, or `?` in the transcript | Open the chat menu. |
| `M-x emagent-refine` | Rewrite the region, or the buffer. `C-/` (undo) reverts it. |
| `M-x emagent-region` | Chat briefly about the region. |
| `M-x emagent-attach-region` | Attach the region to the next prompt of a chat. |
| `M-x emagent-attach-file` | Attach a file to the next prompt of a chat. |

Keys in the chat buffer:

| Key | Action |
|---|---|
| `RET` or `C-c C-c` | Send the prompt at the end of the buffer. |
| `C-j`, `S-RET` | Add a line to the prompt. |
| `M-p`, `M-n` | Earlier and later prompts, in the prompt area. |
| `M-r` (in the prompt), `C-c C-h` | Pick a prompt from the history. |
| `C-c C-u` | Go to a chat that asks or has new output. |
| `C-u C-c C-c` | Send one of the agent's commands. |
| `C-c C-k` | Cancel the turn. |
| `C-c C-d` | Show the Git diff in `diff-mode`. There, `C-c C-c` sends it with your comments, and `C-c C-h` sends one hunk. |
| `C-c C-v` | Review the latest turn; `C-c C-c` sends your feedback. |
| `C-c C-w` | Show the diff, the latest turn and `vc-dir` in side windows. |
| `C-c C-e` | Export the conversation to Org. |
| `C-c C-a` | Attach a file. |
| `C-c C-y` | Copy the latest response, as Markdown. |
| `C-c C-n` | Send the latest prompt again. |
| `C-c C-m` | Change a config option, such as the model or the mode. |
| `C-c C-t` | Set the permission policy: ask, allow or reject. |
| `C-c C-r` | Answer a permission request. |
| `C-c C-s` | Open another session that the agent lists. |
| `C-c C-i` | Show the session status. |
| `C-c C-z`, `C-c C-o` | Fold all tool calls, unfold them. `TAB` folds one section. |

For global shortcuts, hooks, and side window settings, see the
[user manual](docs/emagent.org).

## Development

Requires Emacs 29.1 or later, and Python 3 for the fake agent in the tests.

```sh
make compile     # byte-compile, warnings are errors
make lint-deps   # once: install package-lint into .lint/ (network)
make lint        # checkdoc, and package-lint when it is installed
make test        # ERT suite, offline
make bench       # performance benchmarks
make manual      # docs/emagent.info (needs makeinfo)
make live AGENT=claude   # opt-in tests against a real agent
```

The repository contains the `emagent` UI and the
`emagent-acp-client` library. See [AGENTS.md](AGENTS.md) for contributor
instructions and the [docs index](docs/README.md) for developer references.

## License

GPL-3.0-or-later. See `LICENSE`.
