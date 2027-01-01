# Mail

> Read, write and answer the mail of an IMAP account in a pane, beside your agents. Only you can send: cmds gives
> agents no way to do it.

**What was tested** (0.185.0): reading, writing and sending with a test mail server on a Mac. Not tested yet: the mail services of real providers,
and how Gmail, Apple Mail and Outlook show the mails cmds sends. Send the first mail to yourself to try it.

## Add an account

1. Choose **File › New Mail Pane** (also in the command palette), or run `cmds mail open`.
2. Fill in your name, address, password and the names of the two servers. Your provider's help names them; the ports are usually 993
   (incoming) and 465 (outgoing). For port 587 turn on **The outgoing server starts with STARTTLS (port 587)**.
3. Press **Sign In**. cmds signs in at both servers once and saves the account only when both agree.

The password is kept in this Mac's Keychain. cmds signs in with a password only, not through a browser. Some providers want an *app password*
made on their website instead of your usual one. Google accounts need one. Microsoft accounts (Microsoft 365, Outlook.com and others) do not
work, even with an app password: Microsoft no longer lets programs read mail with a password.

## Read

- The list shows conversations, the newest first. A dot marks what you did not read. In a narrow pane the list and the mail take
  turns; the arrow leads back.
- The menu with the folder's name changes the folder. The search field asks the server; Return searches, Esc ends the search.
- A mail you open is marked as read; without a connection, once there is one again and the pane shows its folder. Flags set in another mail program are shown.
- Pictures from the internet are not loaded: they would tell the sender that you read the mail. **Load Pictures** loads those with an `https` address for this mail.
- A link asks first and shows where it really leads. It opens in a browser pane. A link to a mail address begins a new mail with the
  recipients, subject and text of the link; look at them before you send it. Files the link names are not attached,
  and a link with more than 10 recipients, with more than fit their field (360 characters), or that is too long or cannot be read begins no mail.
- Attachments: **Quick Look** for pictures, PDF, text, sound and films, **Save…** for all. cmds never opens one by itself.

New mail in the folder that the pane shows marks the pane; other folders are not watched. For a macOS notification too, turn on **macOS Notifications for New Mail** in the account menu (the person at the
right). Both say only how many mails came.

## Mark and move

- Right-click a mail in the list, or use the menu with the three dots beside an open mail: **Mark as Unread**, **Flag**, **Archive**,
  **Move to Trash**, **Move to**. In the list they apply to all mails of that conversation; beside an open mail, to that mail alone. The
  Delete key in the list moves the chosen conversation to the Trash.
- A moved mail waits 6 seconds: **Undo** at the bottom keeps it where it was. When you choose another folder or account, or move something else, it goes at once. When you close the pane or quit cmds in those 6 seconds, it is not moved.
- cmds never deletes a mail for good and does not empty the Trash. Your provider may do so after some time.
- Without a connection nothing is marked or moved by hand, and nothing is kept to be done later. When a move fails, a line says why and the mail is in
  the list again. When the server gives no clear answer, for example because the connection ended, cmds says "Perhaps moved"; look in both folders.
- **Archive** and **Move to Trash** are there when the account has such a folder; without an archive folder, **Archive** moves the mail to the folder of all mails, as Gmail has one. Some servers cannot move mails, and some folders can only be read: the menu then leaves moving out.

## Write and send

- The pencil begins a new mail. The arrows beside a mail's subject answer it: **Reply**, or in the menu **Reply to All** and **Forward Mail**.
  Mails are plain text, with the mail you answer quoted below. **Forward Mail** also attaches the files of that mail; remove those you do not want to send. **Signature…** in the account menu adds a signature.
- Separate addresses with commas. Attach files with the paper clip or by dropping them above the text, 18 MB together.
- What you write is saved on this Mac about every second while you type. The arrow puts it aside; **Not sent** at the top brings it back, also
  after a restart.
- Drafts stay on this Mac. To finish one on your phone or in another mail program, press **Move to Drafts at the Server** (the tray with the arrow): it goes to the Drafts
  folder of your account, with its files and recipients, and leaves this Mac. cmds can show it there, but not change it. The button is there when the account has a Drafts folder. If you quit cmds during the move, look in that folder: the draft may be there and on this Mac.
- **Send** asks first when the subject is empty, when the text speaks of an attachment that is not there, or when the address looks like
  one nobody reads. Then the mail waits 6 seconds: **Undo** takes it back. When you press the arrow,
  close the pane, choose another account, open another mail from **Not sent**, or quit cmds in those 6 seconds, the mail is not sent and stays a draft
  under **Not sent**. To let it go, leave it open until it is sent. After the 6 seconds it goes on without the pane; if that fails, the
  mail is under **Not sent**, also when you open a mail pane later.
- A file that could not be attached is named above the mail until you press **Done**, and **Send** asks about it.
- Only the text of an HTML mail is quoted or forwarded: the addresses behind its links are not. When a mail was too long to quote whole, a line says so.
- The copy in the Sent folder does not name those under **Bcc**.
- A copy goes to the Sent folder of your account. If the account has no Sent folder, no copy is made, and the draft goes once the mail is sent. If it cannot be made, the mail stays under **Not sent**: **Make the Copy Again** tries once
  more, **Done** drops it from this Mac. Neither sends the mail again.

**Perhaps sent already.** When the connection ends just before the server's answer, or cmds ends while a mail is being sent, nobody knows whether the server took the mail. cmds
keeps it, says so, and does not send it again by itself. Press **Look in the Sent Folder**: when the mail is there, it was sent. When it is
not, it may have arrived nevertheless; ask the recipient before you press **Send Again…**.

## Ask an agent about a mail

Press **Ask an Agent About This Mail** (the speech bubbles) beside an open mail. cmds shows who gets it, whose service that is, and the text it gets. Press **Put into the Input**,
write your question after the text, and press Return there. Nothing is sent before that; **Cancel** hands over nothing.

- The agent gets the sender, subject, date and text of this one mail, marked as somebody else's words so that it does not take them for yours. That lowers the risk of a mail that
  tries to give the agent orders, but does not remove it: look at what the agent wants to do before you allow it.
- No attachments, no other mails, and no characters you could not see. Quotes that cmds recognizes are left out, and a long mail is cut; the sheet says so. Other quotes, and text that a mail
  hides by its colors or sizes, are part of what you are shown: read it.
- A space is put after the `@` or `$` of a word, so that the agent does not take it for a file or a skill you name.
- You can choose Claude Code, Codex or Antigravity in a terminal of the same workspace on this Mac, with an empty input. Agents that cmds started on a [local model](local-models.md) are not offered.
- What is in the input is on that terminal's screen, also when you open the pane on your phone.

## What is kept, and who can read it

- On this Mac: the lists of the folders you opened, up to 500 MB per account of the mails you opened, drafts with their attachments,
  the account's address, names, servers and signature, and, while Quick Look is open, a copy of that attachment. Without a connection, a pane can still show what is kept of the folder it had open.
  **Remove This Account…** deletes all of this and the password. The mails at the server stay.
- cmds gives agents, the `cmds` command and the iPhone app no way to read or send mail: they see that there is a mail pane, its folder's name and how many mails
  came. An agent that can read your files could read what is kept, as with every other file of yours.
- Until you load pictures or open a link, a mail pane connects only to the two servers you entered, always with encryption. The [privacy policy](https://cmds.n-n.tokyo/en/privacy/#mail)
  lists what goes where.
