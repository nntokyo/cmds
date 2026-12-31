# Mail

> Read, write and answer the mail of an IMAP account in a pane, beside your agents. Only you can send: cmds gives
> agents no way to do it.

## Add an account

1. Choose **File › New Mail Pane** (also in the command palette), or run `cmds mail open`.
2. Fill in your name, address, password and the names of the two servers. Your provider's help names them; the ports are usually 993
   (incoming) and 465 (outgoing). For port 587 turn on **The outgoing server starts with STARTTLS (port 587)**.
3. Press **Sign In**. cmds signs in at both servers once and saves the account only when both agree.

The password is kept in this Mac's Keychain. cmds signs in with a password only, not through a browser. Some providers, Google among them,
want an *app password* made on their website instead of your usual one. Microsoft 365 accounts do not work: Microsoft no longer lets
programs read their mail with a password.

## Read

- The list shows conversations, the newest first. A dot marks what you did not read. In a narrow pane the list and the mail take
  turns; the arrow leads back.
- The menu with the folder's name changes the folder. The search field searches the open folder at the server; Return searches, Esc ends the search.
- The menu of a mail (a right click, or the button with the dots beside the subject) marks it as read or unread, flags it, and moves it to the archive,
  the Trash or a folder. **Undo** at the bottom takes a move back for 6 seconds, or until you move another mail,
  change the folder or close the pane. If cmds quits before then, the
  mail stays where it was. In the list, the Delete key moves to the Trash.
- Pictures from the internet are not loaded: they would tell the sender that you read the mail. **Load Pictures** loads those with an `https` address for this mail.
- A link asks first and shows where it really leads. It opens in a browser pane.
- Attachments: **Quick Look** for pictures, PDF, text, sound and films, **Save…** for all. cmds never opens one by itself.

New mail in the folder that the pane shows marks the pane; other folders are not watched. For a macOS notification too, turn on **macOS Notifications for New Mail** in the account menu (the person at the
right). Both say only how many mails came.

## Write and send

- The pencil begins a new mail. The arrows beside a mail's subject answer it: **Reply**, or in the menu **Reply to All** and **Forward Mail**.
  Mails are plain text, with the mail you answer quoted below. **Signature…** in the account menu adds a signature.
- Separate addresses with commas. Attach files with the paper clip or by dropping them above the text, 18 MB together.
- What you write is saved on this Mac about every second while you type. The arrow puts it aside; **Not sent** at the top brings it back, also
  after a restart. Drafts are not at the server.
- **Send** asks first when the subject is empty, when the text speaks of an attachment that is not there, or when the address looks like
  one nobody reads. Then the mail waits 6 seconds: **Undo** takes it back. When the pane closes, you choose another
  account or open another mail from **Not sent**, or cmds quits meanwhile, it is not sent and stays a draft. After the 6 seconds it goes on without the pane; if that fails, the
  mail is under **Not sent**, also when you open a mail pane later.
- A file that could not be attached is named above the mail until you press **Done**, and **Send** asks about it.
- Only the text of an HTML mail is quoted or forwarded: the addresses behind its links are not. When a mail was too long to quote whole, a line says so.
- The copy in the Sent folder does not name those under **Bcc**.
- A copy goes to the Sent folder of your account. If it cannot be made, the mail stays under **Not sent**: **Make the Copy Again** tries once
  more, **Done** drops it from this Mac. Neither sends the mail again.

**Perhaps sent already.** When the connection ends just before the server's answer, nobody knows whether the server took the mail. cmds
keeps it, says so, and does not send it again by itself. Press **Look in the Sent Folder**: when the mail is there, it was sent. When it is
not, it may have arrived nevertheless; ask the recipient before you press **Send Again…**.

## What is kept, and who can read it

- On this Mac: the lists of the folders you opened, up to 500 MB per account of the mails you opened, drafts with their attachments,
  the account's address, names, servers and signature, and, while Quick Look is open, a copy of that attachment. Without a connection, a pane can still show what is kept of the folder it had open.
  **Remove This Account…** deletes all of this and the password. The mails at the server stay.
- cmds gives agents, the `cmds` command and the iPhone app no way to read or send mail: they see that there is a mail pane, its folder's name and how many mails
  came. An agent that can read your files could read what is kept, as with every other file of yours.
- Until you load pictures or open a link, a mail pane connects only to the two servers you entered, always with encryption. The [privacy policy](https://cmds.n-n.tokyo/en/privacy/#mail)
  lists what goes where.
