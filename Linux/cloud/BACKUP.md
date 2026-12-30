# More than one server: they cover for each other

Run Musiplex Online on two or more devices at home (Android devices, Linux computers, Windows PCs, Macs, any mix)
and, if one is off, being updated or out of battery, another takes over by itself. The
apps switch to whichever one answers, and back again.

A server taken out of the house (a phone server on mobile data) stops counting as home: it no
longer moves your address to wherever it is, so the one still at home keeps serving everyone.
The backup needs one copy of the first server's HTTPS certificate, which it gets while both are
at home; until then its Musiplex Server app says "This backup isn't serving yet".
A Linux backup can instead get its own certificate, so it never needs the first server for it
(Let's Encrypt through DuckDNS, renewed by itself): `sudo bash /opt/musiplex/Linux/cloud/own-cert.sh`
(add `--test` first for a dry run that changes nothing).

- **Your first server** is the one you already set up ([ANDROID.md](ANDROID.md) or
  [LINUX.md](LINUX.md)). It keeps your address, `https://yourname.duckdns.org`.
- **The backup** has a copy of everything: accounts, passwords, invites, everyone's songs,
  playlists and history. It answers at the same name on a second port,
  `https://yourname.duckdns.org:8444`, with the same HTTPS certificate.
- **More backups** (4.1): add as many as you like (up to 12), the same way, each with its own
  pairing code. The first one is on port 8444, the next on 8445, then 8446 and so on. Your first
  server introduces them to each other, so they stay up to date even while it's off.
- **They keep each other up to date** every 15 seconds: a song added, a playlist changed or a
  password set on either one shows up on the other. Whatever changed last wins. Each keeps 2 GB
  free and stops copying songs before that.

## Add a backup

1. **On your first server**, run:

   - Android (in Termux): `musiplex-cloud pair`
   - Windows and Mac: open **Musiplex Server** and press **Add a Backup**
   - Linux: open **Musiplex Server** and press **Add a Backup** (or `sudo musiplex-cloud pair`)

   It shows a pairing code like `7K3Q-D2XM-9APB-40RT`. It works for an hour. There is no letter O in it: every round character is the number zero.
   Keep it to yourself, like a password.

2. **On the backup**, run its setup ([ANDROID.md](ANDROID.md) step 5, or [LINUX.md](LINUX.md)
   step 3). When it asks *Is this your first Musiplex server?*, choose the backup (type `2` in
   Termux). Use the same DuckDNS name and token as your first server, then type the pairing code.
   It checks it's talking to your first server, with the certificate for that address, before it
   sends anything. Any kind can be the first server and any kind the backup. Both have to be on the
   same home network (a Wi‑Fi repeater that makes its own network keeps them apart), unless you use
   [Tailscale](TAILSCALE.md): then they can be anywhere, and you skip step 3.

3. **On your router**, forward one more port: **TCP 8444 → the backup's address**, to the port its
   setup showed (usually 8443). A second backup gets TCP 8445, a third 8446; its setup shows which. Reserve the backup's address too, as you did for the first one.

If one of them later gets a new address at home (another Wi‑Fi, or the router gave it a different
one), the other finds it again by itself. The router's port forwarding still points at the old
address, though, so reserve each one's address on the router.

4. **Try it.** Turn the first server off for a minute: your apps keep playing from the backup.
   Turn it back on: anything you changed meanwhile is copied back.

## Good to know

- Only songs, accounts and settings are copied. Each server makes its own song lists from them,
  so the backup can take a minute after the first copy before everything shows.
- You never need to sign in at the backup's address: the apps learn it when you sign in on your
  first server.
- **Continue with Google** on the backup: add its address to Google too
  (`https://yourname.duckdns.org:8444/account/google/back`, [GOOGLE.md](GOOGLE.md) step 3).
- The two servers talk over your home network with a long secret they made when you paired them;
  wrong secrets are slowed down like wrong passwords.
- See all your servers: `musiplex-cloud servers` (or the Musiplex Server window).
- To stop using a backup, run `musiplex-cloud unpair 8444` (its port) on your first server, or press
  **Take Out** in the Musiplex Server window, then turn it off and remove its router rule. It keeps
  its copy, but nothing new goes to it.
- For more than one backup, update every server to 4.1 or later first.
