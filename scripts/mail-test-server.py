#!/usr/bin/env python3
"""A mail server for tests of cmds' mail parts (docs/internals/testing.md): IMAP over TLS and SMTP (TLS, or STARTTLS), in memory, on
127.0.0.1 only. It sends nothing anywhere: a mail handed to it lands in its own INBOX.

  scripts/mail-test-server.py FOLDER [--imap 14993] [--smtp 14465] [--submission 14587] [--user test --password test]
                              [--mails FOLDER] [--count N]

FOLDER gets `certificate.der` (for `debug.mail`), which the Mac does not trust. `--mails`: its *.eml files
are in the INBOX too; `--count`: so many small mails besides. Ends with Ctrl-C.
"""
import argparse
import base64
import re
import socket
import ssl
import subprocess
import threading
import time
from pathlib import Path

MAIL = b"""From: =?ISO-2022-JP?B?GyRCOzNFRBsoQg==?= <yamada@example.com>\r
To: test@example.com\r
Subject: =?ISO-2022-JP?B?GyRCJDQwTU1qGyhC?=\r
Date: Thu, 31 Dec 2026 12:00:00 +0900\r
Message-ID: <1@example.com>\r
Content-Type: multipart/mixed; boundary=b\r
\r
--b\r
Content-Type: text/plain; charset=ISO-2022-JP\r
\r
\x1b$BF|K\\\x1b(B\r
--b\r
Content-Type: text/plain; name=note.txt\r
Content-Disposition: attachment\r
\r
hello\r
--b--\r
"""


class Box:
    def __init__(self):
        self.lock = threading.RLock()
        self.folders = {"INBOX": [], "Sent": [], "Drafts": [], "Archive": [], "Trash": []}
        self.next = 1
        self.add("INBOX", MAIL, set())

    def add(self, folder, data, flags):
        with self.lock:
            self.folders[folder].append({"uid": self.next, "data": data, "flags": set(flags), "date": time.strftime("%d-%b-%Y %H:%M:%S +0000", time.gmtime())})
            self.next += 1


def tokens(line, literals):
    """The words of a command: quoted texts and literals as they are."""
    out = []
    for match in re.finditer(rb'"((?:[^"\\]|\\.)*)"|\{(\d+)\}|\(([^)]*)\)|([^\s"(]+)', line):
        quoted, literal, group, word = match.groups()
        if literal is not None:
            out.append(literals.pop(0))
        else:
            out.append(re.sub(rb"\\(.)", rb"\1", quoted) if quoted is not None else group if group is not None else word)
    return out


def uids(text, mails):
    chosen = set()
    top = max([m["uid"] for m in mails], default=0)
    for part in text.decode().split(","):
        first, _, last = part.partition(":")
        numbers = [top if n == "*" else int(n) for n in (first, last or first)]
        chosen |= {m["uid"] for m in mails if min(numbers) <= m["uid"] <= max(numbers)}
    return chosen


def imap(connection, box, options):
    file = connection.makefile("rb")
    say = lambda text: connection.sendall(text if isinstance(text, bytes) else text.encode() + b"\r\n")
    say("* OK [CAPABILITY IMAP4rev1 AUTH=PLAIN] test server")
    signed, folder = False, None
    while line := file.readline():
        line, literals = line.rstrip(b"\r\n"), []
        piece = line
        while match := re.search(rb"\{(\d+)\}$", piece):
            say("+ go on")
            literals.append(file.read(int(match[1])))
            piece = file.readline().rstrip(b"\r\n")
            line += piece
        tag, _, rest = line.partition(b" ")
        words = tokens(rest, literals)
        tag, name = tag.decode(), words.pop(0).upper().decode() if words else ""
        if name == "UID" and words:
            name = "UID " + words.pop(0).upper().decode()
        done = lambda text="done": say(f"{tag} OK {text}")
        if name == "CAPABILITY":
            say("* CAPABILITY IMAP4rev1 AUTH=PLAIN IDLE MOVE UIDPLUS SPECIAL-USE")
            done()
        elif name == "AUTHENTICATE":
            say("+ ")
            signed = base64.b64decode(file.readline()) == f"\0{options.user}\0{options.password}".encode()
            done() if signed else say(f"{tag} NO [AUTHENTICATIONFAILED] wrong name or password")
        elif name == "LOGOUT":
            say("* BYE")
            done()
            return
        elif not signed:
            say(f"{tag} NO sign in first")
        elif name == "LIST":
            for each in box.folders:
                use = {"Sent": "\\Sent", "Drafts": "\\Drafts", "Archive": "\\Archive", "Trash": "\\Trash"}.get(each, "")
                say(f'* LIST ({use}) "/" "{each}"')
            done()
        elif name == "SELECT":
            folder = words[0].decode()
            if folder not in box.folders:
                say(f"{tag} NO no such folder")
                continue
            say(f"* {len(box.folders[folder])} EXISTS")
            say("* OK [UIDVALIDITY 1] ids")
            done("[READ-WRITE] open")
        elif name == "APPEND":
            box.add(words[0].decode(), words[-1], words[1].decode().split() if len(words) > 2 else [])
            done()
        elif folder is None:
            say(f"{tag} BAD open a folder first")
        elif name == "UID SEARCH":
            text = words[words.index(b"TEXT") + 1] if b"TEXT" in words else b""
            mails = box.folders[folder]
            named = uids(words[words.index(b"UID") + 1], mails) if b"UID" in words else {m["uid"] for m in mails}
            say(b"* SEARCH " + b" ".join(str(m["uid"]).encode() for m in mails if text in m["data"] and m["uid"] in named) + b"\r\n")
            done()
        elif name == "UID FETCH":
            mails = box.folders[folder]
            named = uids(words[0], mails)
            for place, mail in enumerate(mails, 1):
                if mail["uid"] not in named:
                    continue
                if b"BODY" not in words[1]:
                    say(f'* {place} FETCH (UID {mail["uid"]} FLAGS ({" ".join(sorted(mail["flags"]))}))')
                    continue
                header = b"HEADER" in words[1]
                part = mail["data"].split(b"\r\n\r\n")[0] + b"\r\n\r\n" if header else mail["data"]
                say(f'* {place} FETCH (UID {mail["uid"]} FLAGS ({" ".join(sorted(mail["flags"]))}) RFC822.SIZE {len(mail["data"])} INTERNALDATE "{mail["date"]}" '
                    f'BODY[{"HEADER" if header else ""}]{"" if header else "<0>"} {{{len(part)}}}'.encode() + b"\r\n" + part + b")\r\n")
            done()
        elif name == "UID STORE":
            named = uids(words[0], box.folders[folder])
            for mail in box.folders[folder]:
                if mail["uid"] in named:
                    flags = set(words[2].decode().split())
                    mail["flags"] = mail["flags"] | flags if words[1].startswith(b"+") else mail["flags"] - flags
            done()
        elif name == "UID MOVE":
            chosen = uids(words[0], box.folders[folder])
            for mail in [m for m in box.folders[folder] if m["uid"] in chosen]:
                say(f"* {box.folders[folder].index(mail) + 1} EXPUNGE")
                box.folders[folder].remove(mail)
                box.add(words[1].decode(), mail["data"], mail["flags"])
            done()
        elif name == "IDLE":
            say("+ idling")
            before = len(box.folders[folder])
            connection.settimeout(0.2)
            while True:
                try:
                    if not connection.recv(100):
                        return
                    break
                except (socket.timeout, ssl.SSLWantReadError):
                    if len(box.folders[folder]) != before:
                        before = len(box.folders[folder])
                        say(f"* {before} EXISTS")
            connection.settimeout(None)
            file = connection.makefile("rb")
            done()
        else:
            say(f"{tag} BAD not known")


def smtp(connection, box, options, context=None):
    say = lambda text: connection.sendall(text.encode() + b"\r\n")
    file = connection.makefile("rb")
    say("220 test server")
    signed, recipients = False, []
    while line := file.readline():
        line = line.rstrip(b"\r\n").decode()
        name = line.upper()
        if name.startswith("EHLO"):
            say("250-test\r\n250 " + ("STARTTLS" if context else "AUTH PLAIN"))
        elif name == "STARTTLS" and context:
            say("220 go on")
            connection, context = context.wrap_socket(connection, server_side=True), None
            file = connection.makefile("rb")
        elif name.startswith("AUTH PLAIN ") and not context:
            signed = base64.b64decode(line[11:]) == f"\0{options.user}\0{options.password}".encode()
            say("235 welcome" if signed else "535 wrong name or password")
        elif name == "QUIT":
            say("221 bye")
            return
        elif not signed:
            say("530 sign in first")
        elif name.startswith("MAIL FROM:"):
            recipients = []
            say("250 ok")
        elif name.startswith("RCPT TO:"):
            known = "refused" not in name.lower()
            recipients += [line[9:-1]] if known else []
            say("250 ok" if known else "550 no such person")
        elif name == "DATA" and recipients:
            say("354 go on")
            data = b""
            while (line := file.readline()) not in (b".\r\n", b""):
                data += line[1:] if line.startswith(b".") else line
            box.add("INBOX", data, set())
            say("250 taken")
        else:
            say("500 not known")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("folder", type=Path)
    for name, value in (("--imap", 14993), ("--smtp", 14465), ("--submission", 14587)):
        parser.add_argument(name, type=int, default=value)
    parser.add_argument("--user", default="test")
    parser.add_argument("--password", default="test")
    parser.add_argument("--mails", type=Path)
    parser.add_argument("--count", type=int, default=0)
    options = parser.parse_args()
    options.folder.mkdir(parents=True, exist_ok=True)
    key, certificate = options.folder / "key.pem", options.folder / "certificate.pem"
    subprocess.run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", certificate, "-days", "2", "-subj", "/CN=localhost"],
                   check=True, capture_output=True)
    subprocess.run(["/usr/bin/openssl", "x509", "-in", certificate, "-outform", "der", "-out", options.folder / "certificate.der"], check=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(certificate, key)
    box = Box()
    for number in range(options.count):
        box.add("INBOX", f"From: Sender {number} <s{number}@example.com>\r\nTo: test@example.com\r\nSubject: Mail {number}\r\nMessage-ID: <n{number}@example.com>\r\n\r\nText {number}\r\n".encode(), {"\\Seen"})
    for file in sorted(options.mails.glob("*.eml")) if options.mails else []:
        box.add("INBOX", file.read_bytes(), set())

    def serve(port, talk):
        listener = socket.create_server(("127.0.0.1", port))
        while True:
            connection, _ = listener.accept()

            def one(connection=connection):
                try:
                    talk(connection)
                except (OSError, ValueError, IndexError, KeyError) as error:
                    print(f"{port}: {type(error).__name__} {error}", flush=True)
                finally:
                    connection.close()
            threading.Thread(target=one, daemon=True).start()

    wrap = lambda connection: context.wrap_socket(connection, server_side=True)
    for port, talk in ((options.imap, lambda c: imap(wrap(c), box, options)), (options.smtp, lambda c: smtp(wrap(c), box, options)),
                       (options.submission, lambda c: smtp(c, box, options, context))):
        threading.Thread(target=serve, args=(port, talk), daemon=True).start()
    print("ready", flush=True)
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
