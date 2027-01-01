# Security

What protects a Musiplex Online server (4.5), how to check it, and what's up to you. The apps show the
short version in **Settings › Security**: wrong sign-ins and where they came from, blocked addresses,
bots, new devices, and two-step sign-in.

An attempt isn't a break-in. Bots try every address on the internet, all day long.

## Turn these on

| What | How |
|---|---|
| **Two-step sign-in** (a new device also needs a code from an authenticator app) | Musiplex › Settings › Security › Turn On. If you have a backup server, update it first. |
| **The computer itself:** SSH with keys only, fail2ban, automatic system updates, safer network settings | `sudo musiplex-harden` only shows what it would change. `sudo musiplex-harden apply` asks before each part and keeps a copy; `sudo musiplex-harden undo` puts everything back. |
| **No remote sign-in (SSH) from the internet, only over Tailscale** | Signed in over Tailscale: `sudo musiplex-firewall ssh off`, then, from a **new** connection, `sudo musiplex-firewall ssh keep`. Without that second step it opens again after ten minutes, so you can't lock yourself out. |

## Check it

```sh
sudo musiplex-cloud verify
```

It goes through the list below and says what's right and what isn't. By hand:

```sh
# 1. What listens. Only Caddy may be on 0.0.0.0, * or [::] (80, 443). 8780 and the people's own servers: 127.0.0.1.
sudo ss -tlnp

# 2. The firewall
sudo musiplex-firewall status

# 3. Plain HTTP goes to HTTPS, and browsers are told to stay there (HSTS)
curl -sI http://YOUR-ADDRESS/ | grep -i location
curl -sI https://YOUR-ADDRESS/ | grep -i strict-transport

# 4. TLS 1.3 only: this one must fail (with "musiplex-cloud tls12 on" it works)
curl -sS --tls-max 1.2 https://YOUR-ADDRESS/ping

# 5. No key, no answer: 401 each time
for p in catalog library/files account/me account/security file/x.m4a; do
  curl -s -o /dev/null -w "%{http_code} $p\n" https://YOUR-ADDRESS/$p; done

# 6. Another website's page may not open the live link: 403
curl -s --http1.1 -o /dev/null -w '%{http_code}\n' -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
  -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
  -H 'Origin: https://evil.example' https://YOUR-ADDRESS/ws

# 7. From another network (a phone's mobile data): the inside ports don't answer
nc -vz -w 5 YOUR-ADDRESS 8780
```

An app isn't a website and can say anything in `Origin`, so number 6 only stops other websites. What stops
everyone else: the live link opens for nothing until it has sent a key.

## What's in place

**The way in**
- A firewall that blocks every port but Musiplex's from the internet (Linux). Your home network and Tailscale
  still reach the rest. Each address may have 200 connections open, and open 25 a second.
- Musiplex and each person's own server only listen inside the computer (127.0.0.1). Caddy is in front, with its
  admin port off. TLS 1.3 only, HTTPS with HSTS, plain HTTP is sent on. Slow or oversized requests are cut off.
- There's no database, cache or container. If *you* run Docker, start containers with
  `-p 127.0.0.1:8080:80`: Docker's ports go around the firewall. `musiplex-harden` warns about open ones.

**Signing in**
- Passwords of 10 characters or more, no common ones, kept only as scrypt hashes. Two-step sign-in with recovery
  codes that work once each.
- 20 wrong tries block an address for 15 minutes, and a wrong try makes the next wait longer. Five wrong codes stop an account's codes
  for 15 minutes. Someone guessing from many places doesn't lock you out where you signed in before.
- Every device has its own key; the server only stores its fingerprint. 90 days unused, and it ends. A password
  change ends all others.
- The key is in a cookie no script can read (browser), the Keychain (iPhone, iPad, Mac), or encrypted by the phone or
  by Windows. On Linux it's in a file only you can open. Over plain Tailscale (`http://100.…`) a browser can't use such a cookie, so
  there the page keeps it.
- Apps send the key in a header, not in an address. A song's address has one for songs and covers only,
  which ends within a day.

**Against bots and floods**
- Limits per address and per person, stricter for signing in, making accounts and asking for song keys.
- Looking for other programs (`/wp-login.php` and so on) blocks an address for an hour, and longer each time.
- The live link: only from Musiplex's own pages and the apps, a few waiting ones per address, limits on message size and
  pace, and the key is checked again while it's open.

**The record**
- `sudo musiplex-cloud audit 50` shows the last 50: wrong sign-ins, refusals, limits, blocks, new devices, account
  changes. It's in `/var/lib/musiplex-cloud/.audit.log`, one JSON line each, at most 20 MB. It has internet addresses,
  but no passwords and no keys.

## Old phones

Android 8 and 9 can't do TLS 1.3. If someone has one: `sudo musiplex-cloud tls12 on`, then run setup again.

## Hiding your home's address

With router ports, your address shows your home's IP address. Two ways around that:

- **Tailscale only** ([TAILSCALE.md](TAILSCALE.md)): no open port at all. The safest, if everyone who listens
  can install Tailscale. No bot ever finds it.
- **Cloudflare Tunnel:** also no open port, and Cloudflare is in front. It needs a domain of your own (a DuckDNS name
  can't be used), Cloudflare then decrypts everything in the middle, and its terms have limits on serving media.
  Musiplex doesn't set it up for you. If you do, make sure nothing else can reach port 8780, and close
  the router's ports, or people can go around it.

## What isn't covered

- Passkeys: the apps would need a fixed web address known when they're built, and everyone's server has its own.
- Google sign-ins don't ask for Musiplex's code: turn on 2-Step Verification at Google.
- A Mac or PC at home that you pair with a PIN speaks plain HTTP on your own network. It only answers devices at home
  and on Tailscale (4.5).
- Someone who controls the server can hear and see what's on it.

If something looks wrong: change your password (Settings › Security), which signs every other device out, then
look at `sudo musiplex-cloud audit 200`.
