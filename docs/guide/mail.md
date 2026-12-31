# Mail

> Read, write and answer the mail of an IMAP account in a pane, beside your agents. Only you can send: agents cannot.

## Add an account

1. Choose **File › New Mail Pane** (also in the command palette), or run `cmds mail open`.
2. Fill in your name, address, password and the names of the two servers. Your provider's help names them; the ports are usually 993
   (incoming) and 465 (outgoing). For port 587 turn on **The outgoing server starts with STARTTLS**.
3. Press **Sign In**. cmds signs in at both servers once and saves the account only when both agree.

The password is kept in this Mac's Keychain. Some providers want an *app password* made on their website instead of your usual one.
Accounts that only allow a sign-in in the browser (Google, Microsoft 365) do not work without such a password.

## Read

- The list shows conversations, the newest first. A blue dot marks what you did not read. In a narrow pane the list and the mail take
  turns; the arrow leads back.
- The menu with the folder's name changes the folder. The search field asks the server; Return searches, Esc ends the search.
- The menu of a mail (a right click, or the button with the dots beside the subject) marks it as read or unread, flags it, and moves it to the archive,
  the Trash or a folder. **Undo** at the bottom takes a move back for 6 seconds; cmds that quits before that leaves the mail where it was. The Delete key moves to the Trash.
- Pictures from the internet are not loaded: they would tell the sender that you read the mail. **Load Pictures** loads those with an `https` address for this mail.
- A link asks first and shows where it really leads. It opens in a browser pane.
- Attachments: **Quick Look** for pictures, PDF, text, sound, films and office files, **Save…** for all. cmds never opens one by itself.

New mail marks the pane. For a macOS notification too, turn on **macOS Notifications for New Mail** in the account menu (the person at the
right). Both say only how many mails came.

## Write and send

- The pencil begins a new mail. The arrows beside a mail's subject answer it: **Reply**, or in the menu **Reply to All** and **Forward**.
  Mails are plain text, with the mail you answer quoted below. **Signature…** in the account menu adds a signature.
- Separate addresses with commas. Attach files with the paper clip or by dropping them on the mail, 18 MB together.
- What you write is saved on this Mac a second after you stop typing. The arrow puts it aside; **Not sent** at the top brings it back, also
  after a restart. Drafts are not at the server.
- **Send** asks first when the subject is empty, when the text speaks of an attachment that is not there, or when the address looks like
  one nobody reads. Then the mail waits 6 seconds: **Undo** takes it back. When the pane closes or cmds quits meanwhile, it is not sent and
  stays a draft.
- A copy goes to the Sent folder of your account.

**Perhaps sent already.** When the connection ends just before the server's answer, nobody knows whether the server took the mail. cmds
keeps it, says so, and does not send it again by itself. Press **Look in the Sent Folder**: when the mail is there, it was sent. When it is
not, it may have arrived nevertheless; ask the recipient before you press **Send Again…**.

## What is kept, and who can read it

- On this Mac: the lists of the folders you opened, up to 500 MB of the mails you opened, and drafts with their attachments. Without a connection you can read those.
  **Remove This Account…** deletes them with the password. The mails at the server stay.
- Agents, the `cmds` command and the iPhone app cannot read or send mail: they see that there is a mail pane, its folder's name and how many mails
  came. An agent that can read your files could read what is kept, as with every other file of yours.
- Until you load pictures or open a link, cmds talks only to the two servers you entered. That is always encrypted. The [privacy policy](https://cmds.n-n.tokyo/en/privacy/#mail)
  lists what goes where.
