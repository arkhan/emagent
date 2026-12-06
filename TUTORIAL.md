# Your first emagent chat

In this walkthrough, you’ll open a chat for a project, ask a question
about a file, and save the conversation as Org.

## 1. Open a chat

Follow [Install](README.md#install) to load emagent and
[Agents](README.md#agents) to set up one ACP agent. Open a file in a small
project that you’re comfortable sharing with that agent.

Run `M-x emagent` and choose your agent if asked. The chat opens for the
current project. To pick a different directory explicitly, use
`C-u M-x emagent` and choose the agent and directory.

If the agent asks you to log in, follow its login instructions. Once the
chat is ready, type after the `❯` prompt.

## 2. Send a first prompt

Type this and press `RET` to send it:

> In two sentences, tell me how you can help me get oriented in this project.
> Please answer without running commands or editing files.

The reply appears above the prompt as Org text. If the agent requests
permission, choose an option in the chat or use `C-c C-r` to answer a
pending request. `C-c C-k` cancels the turn.

The chat uses Org mode. Try `TAB` on a heading to fold or expand it,
`C-s` to search, or `M-x imenu` to jump to a turn or tool call. The
transcript is read-only. You can edit the prompt and write it with Org
lists or source blocks as you would in another Org buffer.

If you’ve configured `RET` to add a line, use `C-c C-c` to send prompts
throughout this tutorial.

## 3. Ask about a file

If the project has a `README.md`, enter this at the next prompt.
You can also substitute a relative path with no spaces:

```text
Summarize @README.md in three bullets. Based on it, what should a new contributor read next?
```

The `@path` tells emagent to attach the file with the prompt. For a
path containing spaces, use `C-c C-a` to choose the file and ask
“Summarize the attached file in three bullets.”

Press `RET` to send. If tool calls appear in the reply, move to a tool
heading and press `TAB` to expand it.

## 4. Try slash command completion

At the start of an empty prompt, type `/` and press `C-M-i`
(`M-TAB` in stock Emacs). You can also run `M-x completion-at-point`.
If the agent offers commands, Emacs can complete their names. Type a few
more letters to narrow the candidates, then clear the input when done
exploring. To pick and send a command from a menu, use `C-u C-c C-c`.

The same `completion-at-point` command works after a partial `@path`.
If you already use Corfu, it can show these candidates in the prompt.
If you use Vertico, it can show minibuffer choices such as the agent
picker or prompt history. Stock Emacs can do both kinds of completion.

## 5. Save the conversation

Press `C-c C-e` in the chat to export the conversation to a new Org
buffer. You can edit, annotate, and export that copy with Org commands.
Use `C-x C-w` to save it as an `.org` file.

Back in the chat, `C-c C-g` opens the menu. The
[user manual](docs/emagent.org) covers reviewing diffs, refining selected
text, managing sessions, and customizing emagent.
