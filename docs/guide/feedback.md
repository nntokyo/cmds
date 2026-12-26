# Send feedback

> Tell us what is broken, hard to use or missing, from inside cmds. It becomes an issue (a public post that others can read and
> answer) in cmds' repository on GitHub.
> [日本語](feedback.ja.md)

1. Choose **Help › Send Feedback…** (⌥⌘/, also in the command palette). Your panes go on working.
2. Write what happened, or what would help. The first line becomes the title; you can change it.
3. Read the text on the right. It is exactly what will be sent. Press **Send** (⌘Return). If the button says
   **Continue in Browser**, press it and send the text on the GitHub page that opens.

**The issue is public: anybody can read it, and it shows the name of your GitHub account.**

## What is sent

- Your text and its kind (*Something is broken*, *Hard to use*, *I would like…*).
- The version of cmds and macOS, the Mac's model, its memory size and memory pressure, and cmds' language. Each can be switched
  off under **About This Mac**.
- The line "Sent with Help › Send Feedback" with a short reference such as `fb-1a2b3c4d`, by which cmds sees that a text has arrived
  already.

Nothing else is added to the text: no text from panes, commands, names of folders, workspaces or repositories, page addresses,
account names, variables or crash reports. What you write does not leave your Mac before you press **Send** or **Continue in
Browser**. **Continue in Browser** passes the text to GitHub in the page's address, so it can stay in the browser's history; the
issue becomes public only when you send it there.

Parts of your text that look like a key, a password, an e-mail address or a path in a home folder are marked, and so is an `@name`,
because GitHub notifies the account of that name. cmds asks once more before it sends them. It cannot know every secret, so read the text yourself.

## How it is sent

You need a GitHub account. The GitHub CLI (`gh`) is a separate command line tool; you can send feedback without it.

| The GitHub CLI (`gh`) | What happens |
|---|---|
| signed in to github.com | cmds creates the issue from your GitHub account, whose name is shown beside the button |
| missing or not signed in | The button says **Continue in Browser**. Your browser opens a new issue with the text filled in; sign in to GitHub if it asks, and send it there. If the text is too long for that, cmds puts it on the clipboard: paste it |

When the window opens, cmds asks GitHub for the open issues and, with the GitHub CLI, for the state of the ones you sent. **Similar
open issues** are found on your Mac; the words you type are not sent for it. **Comment** chooses one of them: when you send, your
text is added there instead of making a new issue. **New Issue Instead** takes that back. Without the GitHub CLI, the issue's page
opens and the text is on the clipboard: paste it as a comment.

## Without a network, and after an error

The text stays on your Mac. If cmds cannot tell whether it arrived, for example without a network, **My Feedback** shows *May not
have arrived*. Press **Send** again (after a restart of cmds: **Edit** in **My Feedback**, then **Send**): cmds looks first and sends
it only if it is not there. Until then the text cannot be changed; for something else press **Write Another**.
After some days or weeks the lists cmds looks through may no longer go back so far. It then says so and sends nothing: look for the text on
GitHub, and if it is not there, press **Write as New**.

**My Feedback** lists your drafts and what was sent from this Mac. What went through the GitHub CLI has its number and, while the
CLI is signed in, whether the issue is open or closed. What you continued in the browser is shown as *Opened in the browser*: cmds
cannot see whether you sent it there. **Edit** starts a new text from it. The list is in `feedback.json` in cmds' support folder, readable only by your Mac user.

## Agents

An agent has no command or tool for this window. For issues of your own project there is `track_issue`
([AI agents](ai-agents.md)), which you turn on yourself.
