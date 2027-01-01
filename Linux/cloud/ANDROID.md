# Musiplex Online on an Android device at home

Turn an Android phone, tablet or TV box that stays at home, plugged in and on Wi‑Fi into your
Musiplex Online server. (A Linux computer works too: [LINUX.md](LINUX.md). Set up both and one
covers for the other: [BACKUP.md](BACKUP.md).) It costs nothing, needs no card, and you can reach it from any Wi‑Fi or
mobile data with your own free address, like `https://yourname.duckdns.org`.

**You'll need**

- The Android device: Android 7 or later, 2 GB of memory or more, with plenty of free storage
  (that's the space for everyone's songs). Keep it plugged in.
- The password for your home router's settings page (often printed on a sticker on the router).
- About 30 minutes.

**How it works:** your router sends web traffic from the internet to the device. Termux (a Linux
terminal app) runs Musiplex there, and Caddy adds HTTPS with a free certificate. DuckDNS keeps your
address pointed at your home, even when your internet provider changes your home's address.

---

## Step 1: Check your internet allows it (2 minutes)

Some internet providers share one address between many homes. This is called CGNAT. If yours
does, nothing from outside can reach your router, and port forwarding won't work.

1. On a device on your home Wi‑Fi, open <https://api.ipify.org>. Write down the number it shows.
2. Open your router's settings page. It's usually `http://192.168.1.1` or `http://192.168.0.1`,
   and it's printed on the router. Find the **WAN**, **Internet** or **Public IP** address on its
   status page.
3. If the two numbers are **the same**, you're fine. Go to step 2.

If they're different, or the router's address starts with `100.64` to `100.127`, `10.`, `172.16`
to `172.31` or `192.168.`, you're behind CGNAT. Ask your internet provider for a "public IPv4
address". Many give one for free if you ask. Then carry on.

## Step 2: Get the device ready (10 minutes)

1. Install **Termux** and **Termux:Boot** from GitHub. You don't need a GitHub account. Do this
   on the Android device, in Chrome:
   1. Open <https://github.com/termux/termux-app/releases/latest>. Scroll down to **Assets**
      (tap it if it's closed) and tap the file ending in **`_universal.apk`**. "Universal" works on
      every device, so ignore the other files.
   2. If Chrome warns about the file, tap **Download anyway**, then **Open**. Android asks to allow
      Chrome to install apps: tap **Settings**, turn on **Allow from this source**, go back, and tap
      **Install**.
   3. Open <https://github.com/termux/termux-boot/releases/latest> and do the same with the file
      ending in **`.apk`**.
   4. Then turn **Allow from this source** for Chrome off again: Settings › Apps › Chrome ›
      Install unknown apps.
   - Both must come from the same place (here, GitHub), or they won't work together. Termux isn't
     in the Play Store search, and the old Play Store version can't install everything this needs.
     (F-Droid, <https://f-droid.org>, has both too.)
2. Open **Termux:Boot** once and close it. This lets it start Musiplex whenever the device turns on.
3. Settings › Apps › **Termux** › Battery › **Unrestricted**. Do the same for **Termux:Boot**.
   Android then won't put them to sleep.
4. **Android 14 or later:** turn on Developer options (Settings › About › tap *Build number* 7
   times). Then, in Settings › System › Developer options, turn on **Disable child process
   restrictions**. Otherwise Android may stop Musiplex after a while.
   - On **Android 12 or 13** there's no switch. If you find Musiplex stopped after a day or two,
     see "It stops by itself" at the end of this guide.
5. Give the device a **screen lock** and keep Android up to date. It's going to be a server.

## Step 3: Get your free address (3 minutes)

1. On any device, open <https://www.duckdns.org> and sign in (with Google, GitHub, Reddit or X).
2. Under *domains*, type a name, such as `yourname-music`, and press **add domain**.
3. Keep this page open. You'll need the name, and the **token** shown at the top, in step 5.

The token is like a password for your address. Don't share it.

## Step 4: Set up your router (10 minutes)

Every router looks different. The names in quotes are what to look for.

1. **Find the device's address on your network.** On the device: Settings › Wi‑Fi › your network
   › its details. You'll see an IP address like `192.168.1.23`.
2. **Use the device's real Wi‑Fi hardware address.** In the same Wi‑Fi details, set Privacy (or
   "MAC address type") to **Use device MAC**. Then reconnect.
3. **Give it a fixed address.** On the router's page, find "DHCP reservation", "Address
   reservation", "Static lease" or "Fixed IP". Reserve the device's current address for it.
4. **Forward two ports to it.** Find "Port forwarding", "Virtual server", "NAT" or "Port mapping",
   and add exactly these two rules:

   | Name | Protocol | Outside (WAN) port | To address | Inside (LAN) port |
   |---|---|---|---|---|
   | Musiplex HTTPS | TCP | **443** | the device's address | **8443** |
   | Musiplex HTTP | TCP | **80** | the device's address | **8080** |

   Android apps can't use ports 80 and 443 themselves. That's why the router changes them to
   8080 and 8443. If another app on the device already uses 8080 or 8443 (for example, its own
   web server), the setup in step 5 picks the next free ports and shows you which. Change the
   two rules to those.

Don't use "DMZ", "Exposed host" or UPnP for this. Forward only these two ports.

## Step 5: Install Musiplex (10 minutes)

Open **Termux** on the device. Type each line and press Enter (or paste them):

```sh
pkg upgrade -y
pkg install -y git
git clone --depth 1 https://github.com/Mozaix/Musiplex.git
bash Musiplex/Linux/cloud/setup-android.sh
```

If Termux asks which mirror to use, or whether to keep a file, press Enter for the default.

The setup asks for:

1. **Is this your first Musiplex server?** Type `1`. (Type `2` to make this device a backup for a
   server you already have: see [BACKUP.md](BACKUP.md).)
1. **Your DuckDNS name** (e.g. `yourname-music`) and **token**. The token doesn't show while you
   paste it.
2. **Your name** for Musiplex and a **password** (8 characters or more). You become the owner,
   who can invite people.
3. **Your email** (optional). If you add it, you can sign in with your email, and with Google once
   you set that up.

When it finishes, it prints your address and a summary of the router settings from step 4.

**Already have your own domain?** Point it at your home's address, then run
`bash Musiplex/Linux/cloud/setup-android.sh music.yourdomain.com` instead. If your home's
address changes, you'll need to update the domain yourself.

## Step 6: Check it works from outside

1. On your phone, **turn Wi‑Fi off** so you're on mobile data.
2. Open `https://yourname-music.duckdns.org`. You should see the Musiplex sign-in with a padlock.

If it says the connection isn't private or can't connect, wait a minute and try again. The
certificate can only arrive once the router is set up. To make it try again straight away, run
this in Termux:

```sh
sv restart musiplex-caddy
```

Still not working? See "Something's wrong" below.

## Step 7: Sign in on your devices

- **iPhone / iPad:** tap the connection pill › Settings › **Musiplex Online**. Type the address,
  then your name (or email) and password. Or tap **Continue with Google**.
- **Mac:** Musiplex › Settings › **Musiplex Online**. Sign in, then **Send My Library**. It sends
  your songs (only what's missing) and your playlists, and with *Keep sending new songs and
  playlists* on, it sends what's new every 30 minutes. Playlist changes you make on a phone stay.
- **Windows and Linux app:** Settings › **Musiplex Online**. Sign in, then **Send My Library** (songs and
  playlists, the same as the Mac). It keeps sending while the app runs, even with its window closed.
- **Android:** in the connection sheet, type the address and sign in.
- **Windows, or any computer:** open the address in a browser and sign in.

Your music, playlists and history are now the same on every device, from anywhere.

**Inviting someone:** Settings › Account › **Invite Someone**, or run `musiplex-cloud invite` in
Termux. They open your address, tap *I have an invite code*, and either pick a name and password
or tap **Continue with Google**. Each invited person can use up to 20 GB.

**Continue with Google (optional):** see [GOOGLE.md](GOOGLE.md). It takes about 10 minutes, and
Google doesn't ask for a card.

## Step 8: Test a restart

Restart the device. Wait two minutes without opening Termux, then check your address again from
mobile data. Termux:Boot should have started everything.

---

## Looking after it

Run these in Termux on the device.

| What | Command |
|---|---|
| Update Musiplex | `cd ~/Musiplex && git pull && bash Linux/cloud/setup-android.sh` |
| Update Termux's own software (once a month) | `pkg upgrade -y` |
| Make an invite code | `musiplex-cloud invite` |
| Accounts and space used | `musiplex-cloud users` |
| Change someone's password | `musiplex-cloud passwd NAME` |
| Let someone sign in with an email / Google | `musiplex-cloud email NAME their@email.com` |
| Remove an account | `musiplex-cloud deluser NAME` |
| Add a backup server | `musiplex-cloud pair` ([BACKUP.md](BACKUP.md)) |
| Is it running? | `sv status musiplex-online musiplex-caddy musiplex-duckdns` |
| Restart it | `sv restart musiplex-online` |
| Its log | `tail -n 50 $PREFIX/var/log/sv/musiplex-online/current` |
| HTTPS log | `tail -n 50 $PREFIX/var/log/sv/musiplex-caddy/current` |

**Forgot your password?** In Termux: `musiplex-cloud passwd YOURNAME`. If Google is linked, you
can also just use Continue with Google.

**Back it up.** Everything (accounts, settings and everyone's songs) is in `~/musiplex-cloud`
inside Termux. **Uninstalling Termux deletes it.** To copy it to the device's shared storage, for
example to then copy it to a computer:

```sh
termux-setup-storage
tar czf ~/storage/shared/musiplex-backup.tar.gz -C ~ musiplex-cloud
```

## Security

The whole list, and how to check it: [SECURITY.md](SECURITY.md). Turn on **two-step sign-in** in Musiplex ›
Settings › Security.

What's already in place:

- **HTTPS only.** The certificate renews by itself, and browsers are told never to use plain HTTP
  for your address.
- **Only two ports reach the device:** 80 and 443, through your router, to Caddy. Musiplex itself,
  and each person's own music server, only listen inside the device. Caddy's admin port is off.
  Android doesn't let an app block other apps' ports, so keep it to those two on the router. (A
  Linux server also blocks every unused port itself: [LINUX.md › Security](LINUX.md#security).)
- **Invite-only accounts.** Nobody can sign up without a code from you. Codes work once and expire
  after 14 days.
- **Passwords are stored only as scrypt hashes.** Each device gets its own sign-in key, and only a
  fingerprint of that key is stored. Any device can be signed out (Settings › Account › Sign Out
  Other Devices), changing a password signs out all your other devices, and a device unused for
  90 days is signed out.
- **Guessing is slowed down.** Each wrong password from one address makes the next try wait
  longer. After 20 wrong tries, that address is blocked for 15 minutes, however fast they come, and
  after 50 wrong tries at one account from anywhere, only places that signed in to it before can
  try for 15 minutes. Wrong Listen Together codes count too.
- **Google sign-in uses PKCE and a nonce.** The server checks every answer is from Google and is
  meant for your app, and that the email is confirmed. The code the device gets works once, for
  three minutes, and only on the device that started the sign-in. Musiplex never sees your Google
  password.
- **Every account is separate.** Each person has their own server process and their own folder.
  There are space limits, and the server always keeps 2 GB free.
- **No keys are logged.** The security record (4.5) keeps who signed in, failed to or was refused, with the
  internet address. Pages are sent with headers that stop other sites from framing them or reading
  where links came from.

What's up to you:

- **Use a strong owner password.** If Google is linked, enable 2-Step Verification on that Google
  account.
- **Keep things up to date.** Android, Termux (`pkg upgrade -y`) and Musiplex (the update command
  above) should be updated about once a month.
- **Don't share your DuckDNS token or your router password.** Keep the device's screen lock on.
- **Know what's public.** Anyone who knows your address can see your home's public IP address and
  your sign-in page. That's normal for any home server.
- **Only invite people you know.** Songs are for your own listening: don't use it to share music
  publicly.

## Something's wrong

**Works on mobile data, but not on your home Wi‑Fi.** Your router doesn't support "NAT loopback"
(also called "hairpin NAT"). Look for that setting on the router's page and turn it on. If there
isn't one, at home either turn Wi‑Fi off on the phone, or use Musiplex with your Mac as usual.

**It can't connect from outside at all.**
1. Check step 1 again (CGNAT).
2. Check the port forwarding rules point at the device's *current* address.
3. Check the services are running: `sv status musiplex-online musiplex-caddy`.
4. Some internet providers block port 80 or 443 for home lines. Look at the HTTPS log, or ask them.

**The HTTPS log says the certificate failed.** That almost always means the router isn't
forwarding port 80 or 443 yet. Fix the router, then run `sv restart musiplex-caddy`.

**DuckDNS stopped updating.** Check `tail $PREFIX/var/log/sv/musiplex-duckdns/current`. It should
say `OK` every 5 minutes. If you changed your token, run
`rm ~/.config/musiplex-online/duckdns ~/.config/musiplex-online/domain`, then run the setup again.

**It stops by itself (Android 12 or 13).** Android limits how many background processes apps can
run. On a computer with Android's `adb` tool, connect the device over USB and run this once:

```sh
adb shell "/system/bin/device_config set_sync_disabled_for_tests persistent; /system/bin/device_config put activity_manager max_phantom_processes 2147483647"
```

Also check that Termux's battery setting is still **Unrestricted**.
