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

## Step 3: Download and run it (10 minutes)

1. On the Linux computer, open <https://github.com/Mozaix/Musiplex/releases/latest> and, under
   **Assets**, download **Musiplex-…-Linux-Server.run**.
2. Don't double-click it: that only opens it as a long page of text (in Kate or another text
   editor). Close that without saving. You run it from a terminal instead.
3. Open **Terminal** (Ctrl+Alt+T; on CachyOS and other KDE systems it's called **Konsole**) and run:

   ```sh
   bash ~/Downloads/Musiplex-*-Linux-Server.run
   ```

   If you saved it somewhere else, change `~/Downloads` to that folder.

It asks for your computer's password once (to install the service; the letters don't show as you
type), then:

1. **Is this your first Musiplex server?** Type `1`. (Type `2` to make it a backup for a server
   you already have: see [BACKUP.md](BACKUP.md).)
2. **Your DuckDNS name** and **token**. The token doesn't show while you paste it.
3. **Your name** for Musiplex and a **password** (8 characters or more). You become the owner,
   who can invite people.
4. **Your email** (optional), to sign in with your email, and with Google once you set that up.
5. **On a laptop:** whether to keep it awake. Say yes: it then doesn't go to sleep, even with the
   lid closed, while Musiplex Online runs (the screen still turns off). Keep it plugged in. To let
   it sleep again: `sudo systemctl disable --now musiplex-awake`.

On Arch-based systems (CachyOS, Manjaro, EndeavourOS) it installs Caddy with `pacman`; if the
system's package list is out of date, it brings the system up to date first, as Arch requires.
If you already run the regular Musiplex server on this computer (`Linux/install.sh`), both work
side by side.

When it finishes, it prints your address, this computer's address on your network, and the ports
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
- **Mac:** **Settings › Musiplex Online**, sign in, then **Send My Library**.
- **Android, Windows and Linux apps:** menu › **Musiplex Online**.
- **Any browser:** open your address.

Once you've signed in as the owner, the server shortcuts leave the apps' sidebar. They're still
in **Settings › Your Own Server**.

---

## Looking after it

| What | Command |
|---|---|
| Update Musiplex | download the new `Linux-Server.run` and run it the same way |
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

Updates keep your accounts, songs and settings.

**Back it up.** Everything is in `/var/lib/musiplex-cloud`:

```sh
sudo tar czf ~/musiplex-backup.tar.gz -C /var/lib musiplex-cloud
```

**Continue with Google:** [GOOGLE.md](GOOGLE.md). **Security:** the same as on Android,
see [ANDROID.md › Security](ANDROID.md#security). Keep the computer's own updates on
(`sudo apt upgrade`).
