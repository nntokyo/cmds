# Mail

> Read the mail of an IMAP account in a pane, beside your agents. Writing mail is not possible yet.

## Add an account

1. Choose **File › New Mail Pane** (also in the command palette), or run `cmds mail open`.
2. Fill in your name, address, password and the names of the two servers. Your provider's help names them; the ports are usually 993
   (incoming) and 465 (outgoing). For port 587 turn on **The outgoing server starts with STARTTLS**.
3. Press **Sign In**. cmds signs in at both servers once and saves the account only when both agree.

The password is kept in this Mac's Keychain. Some providers want an *app password* made on their website instead of your usual one.
Google accounts need one. Microsoft accounts (Microsoft 365, Outlook.com and others) do not work, also with an app password: Microsoft no longer
lets programs read mail with a password.

## Read

- The list shows conversations, the newest first. A blue dot marks what you did not read. In a narrow pane the list and the mail take
  turns; the arrow leads back.
- The menu with the folder's name changes the folder. The search field asks the server; Return searches, Esc ends the search.
- A mail you open is marked as read; without a connection, once there is one again and the pane shows its folder. cmds marks nothing else, and does not move or delete mails: use your usual mail program for that. Flags
  set there are shown.
- Pictures from the internet are not loaded: they would tell the sender that you read the mail. **Load Pictures** loads those with an `https` address for this mail.
- A link asks first and shows where it really leads. It opens in a browser pane.
- Attachments: **Quick Look** for pictures, PDF, text, sound and films, **Save…** for all. cmds never opens one by itself.

New mail marks the pane. For a macOS notification too, turn on **macOS Notifications for New Mail** in the account menu (the person at the
right). Both say only how many mails came.

## What is kept, and who can read it

- On this Mac: the lists of the folders you opened, and up to 500 MB of the mails you opened. Without a connection, a pane can still
  show what is kept of the folder it had open.
  **Remove This Account…** deletes them with the password. The mails at the server stay.
- Agents, the `cmds` command and the iPhone app cannot read mail: they see that there is a mail pane, its folder's name and how many mails
  came. An agent that can read your files could read what is kept, as with every other file of yours.
- Until you load pictures or open a link, cmds talks only to the two servers you entered. That is always encrypted.
