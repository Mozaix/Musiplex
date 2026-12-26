# Two to five servers that cover for each other

Run Musiplex Online on two or more devices at home (Android devices, Linux computers, a Raspberry
Pi, in any mix, up to five) and, if one is off, being updated or out of battery, another takes over
by itself. The apps switch to whichever one answers, and back again.

A server taken out of the house (a phone server on mobile data) stops counting as home: it no
longer moves your address to wherever it is, so the one still at home keeps serving everyone.
The backup needs one copy of the first server's HTTPS certificate, which it gets while both are
at home; until then its Musiplex Server app says "This backup isn't serving yet".
A Linux backup can instead get its own certificate, so it never needs the first server for it
(Let's Encrypt through DuckDNS, renewed by itself): `sudo bash /opt/musiplex/Linux/cloud/own-cert.sh`
(add `--test` first for a dry run that changes nothing).

- **Your first server** is the one you already set up ([ANDROID.md](ANDROID.md) or
  [LINUX.md](LINUX.md)). It keeps your address, `https://yourname.duckdns.org`.
- **Each backup** (up to four) has a copy of everything: accounts, passwords, invites, everyone's
  songs, playlists and history. It answers at the same name on a port of its own, with the same
  HTTPS certificate: `https://yourname.duckdns.org:8444` for the first backup, then 8445, 8446 and
  8447. Your first server gives out the ports, so two backups never get the same one.
- **They keep each other up to date** every 15 seconds: a song added, a playlist changed or a
  password set on either one shows up on the others, also while your first server is off. Whatever changed last wins. Each keeps 2 GB
  free and stops copying songs before that.

## Add a backup

Do this once for each backup. Every backup joins your **first server**, never another backup. To have
more than one backup, update Musiplex on your first server first (4.0 and older only know one).

1. **On your first server**, run:

   - Android (in Termux): `musiplex-cloud pair`
   - Linux: open **Musiplex Server** and press **Add a Backup** (or `sudo musiplex-cloud pair`)

   It shows a pairing code like `7K3Q-D2XM-9APB-40RT`. It works for an hour. There is no letter O in it: every round character is the number zero.
   Keep it to yourself, like a password.

2. **On the backup**, run its setup ([ANDROID.md](ANDROID.md) step 5, or [LINUX.md](LINUX.md)
   step 3). When it asks *Is this your first Musiplex server?*, choose the backup (type `2` in
   Termux). Use the same DuckDNS name and token as your first server, then type the pairing code.
   It checks it's talking to your first server, with the certificate for that address, before it
   sends anything. Either one can be the first server and either the backup: Android and Android,
   Linux and Linux, or one of each. Both have to be on the same home network (a Wi‑Fi repeater
   that makes its own network keeps them apart).

3. **On your router**, forward one more port: **the outside port its setup showed (TCP 8444 for
   the first backup, 8445 for the second…) → the backup's address**, to the port it showed there
   (usually 8443). Reserve the backup's address too, as you did for the first one.

If one of them later gets a new address at home (another Wi‑Fi, or the router gave it a different
one), the others find it again by itself. The router's port forwarding still points at the old
address, though, so reserve each one's address on the router.

4. **Try it.** Turn the first server off for a minute: your apps keep playing from the backup.
   Turn it back on: anything you changed meanwhile is copied back.

## Good to know

- Only songs, accounts and settings are copied. Each server makes its own song lists from them,
  so the backup can take a minute after the first copy before everything shows.
- You never need to sign in at the backup's address: the apps learn it when you sign in on your
  first server.
- **Continue with Google** on the backup: add its address to Google too
  (`https://yourname.duckdns.org:8444/account/google/back`, and the same with each other backup's port; [GOOGLE.md](GOOGLE.md) step 3).
- The servers talk over your home network, each two with a long secret of their own; wrong secrets are slowed down like wrong passwords.
- **See the group:** `musiplex-cloud servers` lists every server, with its address and outside port.
- **Take a backup out:** on your first server, run `musiplex-cloud unpair 8444` (its outside port;
  with `sudo` on Linux), then turn that backup off and remove its router rule. Its place is free for
  another one. Its copy of your music stays on it.
- A backup that still has an older Musiplex (4.0 or before) keeps working: it copies through your
  first server only, so it doesn't get changes while that one is off. Update it when you can.
