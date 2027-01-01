# Musiplex Online on a Linux computer at home

Turn a Linux computer that stays on at home (a spare PC, a laptop or a Raspberry Pi) into
your Musiplex Online server. It's the same server as on an Android device at home
([ANDROID.md](ANDROID.md)), set up by one download. It costs nothing, needs no card, and you
reach it from anywhere at your own free address, like `https://yourname.duckdns.org`.

The apps show the same steps as a guide that plays like a video: **Linux Server** in the sidebar
(or menu), or **Settings › Your Own Server › Linux Server**.

**You'll need**

- A computer that stays on, with **Ubuntu, Debian, Linux Mint, Raspberry Pi OS, CachyOS, Arch,
  Manjaro, EndeavourOS or Fedora**, and plenty of free storage (that's the space for everyone's songs). A cable to the router is best.
- The password for your home router's settings page (often printed on a sticker on the router).
- About 20 minutes.

**How it works:** your router sends web traffic from the internet to the computer. Musiplex runs
there as a background service, and Caddy adds HTTPS with a free certificate. DuckDNS keeps your
address pointed at your home, even when your internet provider changes your home's address.

---

## Step 1: Check your internet allows it (2 minutes)

On your home network, open <https://api.ipify.org> and note the number. Then open your router's
settings page (often `http://192.168.1.1` or `http://192.168.0.1`) and find its **WAN** or
**Internet** IP address. If they're the same, you're fine. If they're different, your provider
shares one address between homes (CGNAT) and nothing from outside can reach you: ask them for a
public IPv4 address first.

## Step 2: Get your free address (3 minutes)

1. Open <https://www.duckdns.org> and sign in (Google, GitHub and others work).
2. Type a name, e.g. `yourname-music`, and press **add domain**.
3. Keep the page open: the installer asks for the name and the **token** at the top of the page.
   The token is like a password: don't share it.

## Step 3: Download it and open the setup (10 minutes)

1. On the Linux computer, open <https://github.com/Mozaix/Musiplex/releases/latest> and, under
   **Assets**, download **Musiplex-…-Linux-Server.tar.gz**.
2. In your Downloads folder, right-click it and choose **Extract › Extract archive here** (on
   GNOME: **Extract**). You get a folder called **Musiplex Server …**.
3. In that folder, double-click **Set Up Musiplex Server**. The **Musiplex Server** window opens
   and asks everything there; no terminal needed.

In the window:

1. **Is this your first Musiplex server?** Choose **Yes, my first server**. (Choose the backup to
   add it to a server you already have: see [BACKUP.md](BACKUP.md).)
2. **Your DuckDNS name** and **token**.
3. **Your name** for Musiplex and a **password** (8 characters or more). You become the owner,
   who can invite people. **Your email** is optional, to sign in with your email, and with Google
   once you set that up.
4. **On a laptop:** leave **Keep this laptop awake** on. It then doesn't go to sleep, even with
   the lid closed, while Musiplex Online runs (the screen still turns off). Keep it plugged in.

Press **Set It Up**. Your computer asks for its password once, in its own password box, to install
the server. The window shows each step, and at the end what to set on your router.

Afterwards, **Musiplex Server** is in your app menu (search for it). It shows whether the server is
running and whether the backup answers, and warns you if this computer's address changed (on
another Wi‑Fi, for example). Its buttons restart the server, invite someone and add a backup, and
**Download and Install** gets a newer Musiplex straight from GitHub. The server itself runs in the background, with the window closed and after a restart.

**Double-clicking only shows text?** Some desktops don't run icons from a download (GNOME, for
example). Open a terminal in that folder (right-click › Open in Terminal) and type
`bash musiplex-server.run`: it asks the same questions there.

**No screen** (a Raspberry Pi you reach over SSH)? Download **Musiplex-…-Linux-Server.run**
instead and run it in the terminal: `bash Musiplex-*-Linux-Server.run`. Don't double-click the
.run file: that only opens it as text (in Kate, for example).

On Arch-based systems (CachyOS, Manjaro, EndeavourOS) it installs Caddy with `pacman`; if the
system's package list is out of date, it brings the system up to date first, as Arch requires.
If you already run the regular Musiplex server on this computer (`Linux/install.sh`), both work
side by side.

When it finishes, it shows your address, this computer's address on your network, and the ports
to forward.

What it installs: Python and Caddy, Musiplex in `/opt/musiplex`, everyone's accounts and songs in
`/var/lib/musiplex-cloud`, and three services (`musiplex-cloud`, `musiplex-caddy` and a DuckDNS
timer) that start whenever the computer turns on. Musiplex runs as its own `musiplex` user, not
as you. It uses its own copy of Caddy, so a web server you already run is left alone.

## Step 4: Set up your router (5 minutes)

On the router's settings page:

1. **Reserve the computer's address** (*DHCP reservation*, *Static IP* or *Address
   reservation*), so it always gets the address the installer showed.
2. **Forward two ports** (*Port forwarding*, *Port mapping*, *Virtual server* or *NAT*) to that
   address: **TCP 80 → 80** and **TCP 443 → 443** (or the ports the installer showed, if another
   program already used 80 or 443).

Don't use DMZ or UPnP.

Then fetch the HTTPS certificate straight away: `sudo systemctl restart musiplex-caddy`.

## Step 5: Check it works from outside

On your phone, **turn Wi‑Fi off** and open `https://yourname-music.duckdns.org` (with your name).
You should see the Musiplex sign-in with a padlock. If not, wait a minute and try again.

## Step 6: Sign in on your devices

- **iPhone and iPad:** menu › **Musiplex Online**, type your address and sign in.
- **Mac:** **Settings › Musiplex Online**, sign in, then **Send My Library** (your songs and playlists).
- **Android, Windows and Linux apps:** menu › **Musiplex Online**.
- **Any browser:** open your address.

Once you've signed in as the owner, the server shortcuts leave the apps' sidebar. They're still
in **Settings › Your Own Server**.

---

## Looking after it

| What | Command |
|---|---|
| Update Musiplex | open **Musiplex Server** › **Updates** › **Download and Install** (or run a new download's **Set Up Musiplex Server**) |
| See how it's doing | open **Musiplex Server** from the app menu |
| Make an invite code | `sudo musiplex-cloud invite` |
| Accounts and space used | `sudo musiplex-cloud users` |
| Change someone's password | `sudo musiplex-cloud passwd NAME` |
| Let someone sign in with an email / Google | `sudo musiplex-cloud email NAME their@email.com` |
| Remove an account | `sudo musiplex-cloud deluser NAME` |
| Add a backup server | `sudo musiplex-cloud pair` ([BACKUP.md](BACKUP.md)) |
| Is it running? | `systemctl status musiplex-cloud musiplex-caddy` |
| Restart it | `sudo systemctl restart musiplex-cloud` |
| Its log | `journalctl -u musiplex-cloud -n 50` |
| HTTPS log | `journalctl -u musiplex-caddy -n 50` |
| Which ports are open to the internet | `sudo musiplex-firewall status` |
| Let one more in (a game server, say) | `sudo musiplex-firewall open 25565` (`close 25565` takes it back) |

Updates keep your accounts, songs and settings.

## Security

Everything that's in place, and how to check it: [SECURITY.md](SECURITY.md). `sudo musiplex-cloud verify` goes through
it for you, and `sudo musiplex-harden` shows what else the computer itself could use, changing nothing.

- **Unused ports are blocked from the internet** (4.1). Only Musiplex's own ports get through, over
  IPv4 and IPv6. Every other program on the computer stays reachable from your home network, and from
  Tailscale, but not from outside. **Musiplex Server › Protection from the internet** shows it, with
  buttons to open a port or turn it off. It works alongside `ufw` and `firewalld`. Ports that Docker
  publishes aren't covered.
- **Remote sign-in (SSH)** is blocked from outside too, unless the computer has an internet address of
  its own (a rented server) or someone signed in from the internet lately. To open it:
  `sudo musiplex-firewall open 22`.
- **Wrong passwords:** after 20 from one place, that place waits 15 minutes, however fast they come.
  Someone guessing from many places doesn't lock you out of your own account.
- **Locked-down services:** Musiplex and Caddy run as their own user, can't see your files and can't
  change the system. Musiplex itself only listens inside the computer; Caddy handles HTTPS.
- **Up to you:** keep the system updated, use a long password that you use nowhere else, and forward
  only Musiplex's ports on the router (no DMZ or UPnP).

**Back it up.** Everything is in `/var/lib/musiplex-cloud`:

```sh
sudo tar czf ~/musiplex-backup.tar.gz -C /var/lib musiplex-cloud
```

**Continue with Google:** [GOOGLE.md](GOOGLE.md). **Security:** the same as on Android,
see [SECURITY.md](SECURITY.md). Keep the computer's own updates on
(`sudo apt upgrade`).
