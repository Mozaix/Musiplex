# Musiplex Online

Your own always-on Musiplex server on the internet, with sign-in. Your music, playlists, history
and mixes are there from anywhere, on every device you sign in on, even when your Mac is off or
somewhere else.

- **You and people you invite.** Each account has its own music, playlists and history. Nobody
  sees anyone else's. There's no open sign-up: people join with an invite code from you.
- **Every device.** Every Musiplex app has a *Musiplex Online* sign-in (menu or sidebar), and
  any browser can open your address. The apps also have the set-up guides: **Settings › Your Own
  Server**.
- **Sign in your way.** Use your name or email with a password, or **Continue with Google**
  ([GOOGLE.md](GOOGLE.md)).
- **Free.** HTTPS comes from Caddy with a free certificate.

Keep it to yourself and people you know. Songs are for your own listening: don't share music you
don't have the rights to with the public.

## Where it runs

Pick one:

- **An Android device at home** (phone, tablet or TV box, plugged in on your Wi‑Fi): no account
  with a card, and a free `yourname.duckdns.org` address. Your router forwards two ports to it.
  → **[ANDROID.md](ANDROID.md)**
- **A Linux computer at home** (a spare PC or a Raspberry Pi): the same, set up by one download
  (`Musiplex-…-Linux-Server.tar.gz`: double-click **Set Up Musiplex Server**). → **[LINUX.md](LINUX.md)**
- **A Windows PC at home**: run Musiplex's Windows installer and tick **Musiplex Server**.
- **A Mac at home** (4.4): `Musiplex-Server-…-Mac-Apple-Silicon.zip`, or `…-Mac-Intel.zip` on an older Mac. Put
  **Musiplex Server** in Applications and open it.
- **Two or more of them**, of any kind and in any order, so if one is off another takes over by itself.
  → **[BACKUP.md](BACKUP.md)**

You can reach any of them through **ports on your router**, or with **Tailscale** and no ports at all (4.4).
→ **[TAILSCALE.md](TAILSCALE.md)**

Or:

- **A Linux server on the internet**, such as Oracle Cloud's *Always Free* server (4 ARM cores,
  24 GB of memory and 200 GB of storage, but Oracle asks for a card to check it's you), or any
  Ubuntu machine with a public address. → the steps below

The security in place, how to check it, and what's up to you: [SECURITY.md](SECURITY.md).
On Linux, every port Musiplex doesn't use is also blocked from the internet:
[LINUX.md › Security](LINUX.md#security).
It's the same on both.

---

# On a Linux server (Oracle Cloud)

## 1. Make an Oracle Cloud account

1. Go to <https://www.oracle.com/cloud/free/> and sign up. Oracle asks for a card to check it's you.
   The Always Free parts don't cost anything.
2. Pick your **home region** carefully, because you can't change it later. Choose one near you.

## 2. Make the server

In the Oracle Cloud console: **Compute › Instances › Create instance**.

1. **Image:** Canonical Ubuntu 24.04 (22.04 works too).
2. **Shape:** *Ampere* › `VM.Standard.A1.Flex`, with **4 OCPUs** and **24 GB** of memory. This is
   the most Always Free allows.
3. **Networking:** keep "Create new virtual cloud network" and "Assign a public IPv4 address".
4. **SSH keys:** "Generate a key pair for me", then download the private key. You need it to log in.
5. **Boot volume:** tick "Specify a custom boot volume size" and enter up to **200 GB**. That's
   the space for everyone's songs.
6. Click **Create**. If it says *Out of capacity*, try another *availability domain*, or try again
   later.

Write down the server's **public IP address** from its page.

## 3. Open the web ports

On the server's page: **Subnet** › **Security Lists** › the default list › **Add Ingress Rules**.
Add two rules, each with source `0.0.0.0/0`, protocol TCP, and destination port `80` for the first
and `443` for the second. Port 80 is only used to get the HTTPS certificate.

## 4. Install Musiplex Online

On your Mac, in Terminal:

```sh
chmod 600 ~/Downloads/ssh-key-*.key
ssh -i ~/Downloads/ssh-key-*.key ubuntu@YOUR.SERVER.IP
```

Then, on the server:

```sh
sudo apt-get install -y git
git clone --depth 1 https://github.com/Mozaix/Musiplex.git
sudo bash Musiplex/Linux/cloud/setup.sh
```

It installs everything, gets HTTPS working and asks you for **your name and a password**. That's
your owner account. When it finishes, it prints your address, such as
`https://1-2-3-4.sslip.io`.

If you have your own domain, point it at the server's IP first and then run
`sudo bash Musiplex/Linux/cloud/setup.sh music.yourdomain.com`.

## 5. Sign in everywhere

- **Mac:** Musiplex › Settings › **Musiplex Online**. Sign in, then **Send My Library**. It sends
  your songs (only what's missing) and your playlists, and with *Keep sending new songs and
  playlists* on, it sends what's new every 30 minutes. Playlist changes you make on a phone stay.
- **Windows and Linux app:** Settings › **Musiplex Online**. Sign in, then **Send My Library** (songs and
  playlists, the same as the Mac). It keeps sending while the app runs, even with its window closed.
- **iPhone / iPad:** tap the connection pill › Settings › **Musiplex Online**. Type the address,
  your name (or email) and password, then tap Sign In, or tap Continue with Google. Sign Out goes
  back to your Mac at home.
- **Android:** in the connection sheet, type the address (like `1-2-3-4.sslip.io`) and sign in.
- **Windows, or any computer:** open the address in your web browser and sign in.

To add songs from a phone or browser, use Settings › Account › **Upload Songs…**. The Floaters
folder on your phone also sends to Musiplex Online.

## Inviting people

In the app: Settings › Account › **Invite Someone** (only the owner sees it). Or, on the server:

```sh
musiplex-cloud invite
```

Send them the code and the address. They tap *I have an invite code* and make their own account.
Each invited person can use up to 20 GB.

## Looking after it

| What | Command (on the server) |
|---|---|
| Update Musiplex | `cd Musiplex && git pull && sudo bash Linux/cloud/setup.sh` |
| See accounts and space used | `musiplex-cloud users` |
| Change a password | `musiplex-cloud passwd NAME` |
| Remove an account | `musiplex-cloud deluser NAME` |
| Let someone sign in with an email / Google | `musiplex-cloud email NAME their@email.com` |
| Continue with Google | `musiplex-cloud google` ([GOOGLE.md](GOOGLE.md)) |
| Is it safe? A checklist | `sudo musiplex-cloud verify` ([SECURITY.md](SECURITY.md)) |
| Who tried to get in | `sudo musiplex-cloud audit 50`, or Settings › Security in the app |
| Someone lost their authenticator app | `musiplex-cloud twostep NAME off` |
| Is it running? | `systemctl status musiplex-cloud caddy` |
| Its log | `journalctl -u musiplex-cloud -n 50` |

Everything (accounts and songs) is in `/var/lib/musiplex-cloud`. Changes made with these commands
are picked up straight away, without a restart.

**Idle servers:** Oracle can take back Always Free servers that sit idle for a long time.
Upgrading the account to *Pay As You Go* stops that, and Always Free resources stay free. It's
worth setting a budget alert in the console if you do. Check Oracle's current terms.

## How it fits together

```
phone / Mac / browser ──HTTPS──> (router) ──> Caddy ──> musiplex_cloud.py ──> musiplex_server.py --cloud (one per person)
                                                              │
                                                              └── Google (only for Continue with Google)
```

`musiplex_cloud.py` handles accounts, invites and space limits. It passes each person's requests
to their own Musiplex server, which only listens on the machine itself. It speaks the same
protocol as at home, so playback, playlists, Smart Shuffle, mixes and Listen Together all work.
Listen Together links work from anywhere.
