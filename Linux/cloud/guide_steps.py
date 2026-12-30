"""The "Host Your Own Server" guides, step by step, for the apps.

  python3 Linux/cloud/guide_steps.py swift > Shared/ServerGuideSteps.swift
  python3 Linux/cloud/guide_steps.py js       (the SERVER_GUIDE line in Client/musiplex.html)

Keep the examples made up: no real addresses, names or codes.
"""
import json, sys
GUIDES = {"android": [], "linux": [], "windows": [], "mac": []}
S = GUIDES["android"]
def step(title, body, scene, command=None, link=None, label=None):
    S.append(dict(title=title, body=body, command=command, link=link, label=label, scene=scene))
def sc(kind, bar, *lines): return dict(kind=kind, bar=bar, lines=[dict(s=s, t=t) for s, t in lines])

def tailscale(where, *how):
    """Every guide's second step (4.4): Tailscale, in place of the router's ports."""
    step("Router ports, or Tailscale?",
         "There are two ways to reach your server. With ports, you open two on your router and get a free address: it works on any device, also for people you invite. With Tailscale, you set nothing on the router, and it also works when your provider shares one address between homes: install the free Tailscale app on " + where + " and on every device you listen on, and sign in to the same account on all of them. The setup asks which one you want. If you choose Tailscale, skip the steps about your internet, DuckDNS, the router and checking from outside, and sign in with the address that the setup shows at the end.",
         sc("browser", "How do your devices reach it?", ("out", "○ Ports on my router"), ("hl", "◉ Tailscale"), *how),
         link="https://tailscale.com/download", label="Get Tailscale")

# ---- an Android device at home (Termux)
step("What you need",
     "An Android phone, tablet or TV box that can stay at home, plugged in and on Wi‑Fi (Android 7 or newer, with free space for the music). Your router's password, which is usually on a sticker on the router. About 30 minutes. It's free, and nothing asks for a card.",
     sc("phone", "Your Android device", ("ok", "✓ Plugged in"), ("ok", "✓ On your home Wi‑Fi"), ("ok", "✓ Android 7 or newer"), ("ok", "✓ Free space for music")))
tailscale("the Android device (from Google Play)", ("ok", "✓ Nothing to set on the router"))
step("Check your internet allows it",
     "On your home Wi‑Fi, open api.ipify.org and note the number. Then open your router's page (often 192.168.1.1 or 192.168.0.1) and find its WAN or Internet IP. The same number means you're fine. A different one means your provider shares one address between homes (CGNAT): ask them for a public IPv4 address first.",
     sc("browser", "api.ipify.org", ("big", "203.0.113.7"), ("out", "Router › WAN IP: 203.0.113.7"), ("ok", "Same number ✓")),
     link="https://api.ipify.org", label="Open api.ipify.org")
step("Install Termux",
     "On the Android device, open Chrome and go to Termux's download page. Scroll to Assets (tap it if it's closed) and tap the file ending in _universal.apk. Tap Download anyway, then Open. When Android asks, tap Settings, turn on Allow from this source, go back and tap Install. (Termux isn't in the Play Store search.)",
     sc("browser", "github.com/termux/termux-app/releases", ("out", "▾ Assets"), ("out", "termux-app_…_arm64-v8a.apk"), ("hl", "termux-app_…_universal.apk"), ("out", "Source code (zip)")),
     link="https://github.com/termux/termux-app/releases/latest", label="Open Termux's download page")
step("Install Termux:Boot",
     "Same again from Termux:Boot's page: tap the file ending in .apk and install it. Open Termux:Boot once, then close it, so it can start your server whenever the device turns on. Then turn Allow from this source off again (Settings › Apps › Chrome › Install unknown apps).",
     sc("browser", "github.com/termux/termux-boot/releases", ("out", "▾ Assets"), ("hl", "termux-boot-app_…debug.apk"), ("out", "checksums-sha256.txt")),
     link="https://github.com/termux/termux-boot/releases/latest", label="Open Termux:Boot's download page")
step("Keep it running",
     "Settings › Apps › Termux › Battery › Unrestricted, and the same for Termux:Boot, so Android doesn't put them to sleep. On Android 14 or newer, also turn on Developer options (Settings › About › tap Build number 7 times), then Settings › Developer options › Disable child process restrictions.",
     sc("phone", "Settings › Apps › Termux › Battery", ("hl", "◉ Unrestricted"), ("out", "○ Optimised"), ("out", "○ Restricted")))
step("Get a free address",
     "On any device, open duckdns.org and sign in (Google is fine). Type a name such as yourname-music and tap add domain. Keep the page open: you'll need the name and the token shown at the top. The token is like a password, so don't share it.",
     sc("browser", "duckdns.org", ("out", "token: a1b2c3d4-…"), ("hl", "yourname-music  .duckdns.org"), ("btn", "add domain")),
     link="https://www.duckdns.org", label="Open duckdns.org")
step("Find the device's address",
     "On the Android device: Settings › Wi‑Fi › tap your network. Write down its IP address, like 192.168.1.23. You'll need it for the router.",
     sc("phone", "Settings › Wi‑Fi › Home Wi‑Fi", ("out", "Status: Connected"), ("hl", "IP address: 192.168.1.23"), ("out", "Frequency: 5 GHz")))
step("Reserve that address",
     "Open your router's page and sign in (the password is usually on its sticker). Find DHCP reservation, Static IP or Address reservation. Add the device's hardware (MAC) address, which the router's list of connected devices shows, with the IP address from the last step. Now the device always gets the same address.",
     sc("router", "Router › LAN › DHCP Static IP", ("field", "MAC address: 3A:5F:…:7C:21"), ("hl", "IP address: 192.168.1.23"), ("btn", "Apply")))
step("Forward two ports",
     "Find Port forwarding, Port mapping, Virtual server or NAT. Make one rule for the device's address with two lines: TCP 443 → 8443 and TCP 80 → 8080. Don't use DMZ or UPnP. If the setup later picks other ports, change these to match (step 14).",
     sc("router", "Router › Forward Rules › Port Mapping", ("field", "Internal host: 192.168.1.23"), ("hl", "TCP  443 → 8443"), ("hl", "TCP  80 → 8080"), ("btn", "Apply")))
step("Open Termux and update it",
     "Open Termux on the Android device. Copy this line, paste it into Termux (long-press › Paste) and press Enter. If it asks a question, press Enter. Wait until the $ comes back before the next step.",
     sc("terminal", "Termux", ("cmd", "pkg upgrade -y"), ("out", "Reading package lists... Done"), ("out", "Setting up …"), ("cmd", "")),
     command="pkg upgrade -y")
step("Install git",
     "Paste this line and press Enter. git is what downloads Musiplex in the next step.",
     sc("terminal", "Termux", ("cmd", "pkg install -y git"), ("out", "Setting up git …"), ("cmd", "")),
     command="pkg install -y git")
step("Download Musiplex",
     "Paste this line and press Enter. It's all one line, web address included.",
     sc("terminal", "Termux", ("cmd", "git clone --depth 1 https://github.com/Mozaix/Musiplex.git"), ("out", "Cloning into 'Musiplex'..."), ("cmd", "")),
     command="git clone --depth 1 https://github.com/Mozaix/Musiplex.git")
step("Run the setup",
     "Paste this line and press Enter. It installs everything, then asks whether this is your first server (type 1), your DuckDNS name, your DuckDNS token (it doesn't show while you paste), a name and password for you (you'll be the owner, who can invite people) and, if you like, your email.",
     sc("terminal", "Termux", ("cmd", "bash Musiplex/Linux/cloud/setup-android.sh"), ("hl", "Is this your first Musiplex server?  1"), ("out", "==> Your free address (duckdns.org)"), ("hl", "The name you picked: yourname-music"), ("hl", "Your DuckDNS token: "), ("hl", "Your name: sam"), ("hl", "Password: ")),
     command="bash Musiplex/Linux/cloud/setup-android.sh")
step("Match the router to the ports",
     "Near the end, the setup shows which ports it uses, such as: Caddy will use ports 8081 and 8443. If they aren't 8080 and 8443 (another app already used one), change the router rule from step 9 to match: 80 → the first number, 443 → the second.",
     sc("terminal", "Termux", ("hl", "Caddy will use ports 8081 and 8443 on this device."), ("out", "Your address: https://yourname-music.duckdns.org"), ("hl", "Forward TCP port 80  → 192.168.1.23 port 8081"), ("hl", "Forward TCP port 443 → 192.168.1.23 port 8443")))
step("Check it from outside",
     "On your phone, turn Wi‑Fi off and open https://yourname-music.duckdns.org (with your name). You should see the Musiplex sign-in with a padlock. If not, wait a minute, or paste the line below into Termux to fetch the certificate again.",
     sc("browser", "🔒 yourname-music.duckdns.org", ("big", "Musiplex"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")),
     command="sv restart musiplex-caddy")
step("Sign in everywhere",
     "iPhone and iPad: menu › Musiplex Online. Mac: Settings › Musiplex Online, then Send My Library (songs and playlists). Windows and Linux: Settings › Musiplex Online, then Send My Library. Android: Settings › Musiplex Online. Any browser: open your address. To add someone: Settings › Account › Invite Someone.",
     sc("phone", "Musiplex › Musiplex Online", ("field", "yourname-music.duckdns.org"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")))
step("Add a backup server (optional)",
     "A second Android device, a Windows PC, a Mac or a Linux computer can keep a copy of everything and take over by itself when this one is off. On this server, paste the line below: it shows a pairing code. On the other device, run its setup, type 2 (a backup) and then the code. With router ports, then forward one more port on the router: TCP 8444 → the backup's address and the port its setup shows. Add more the same way: each gets the next port (8445, 8446 …). With Tailscale there are no ports to set.",
     sc("terminal", "Termux", ("cmd", "musiplex-cloud pair"), ("out", "Pairing code for your backup server (works for an hour):"), ("hl", "7K3Q-D2XM-9APB-40RT"), ("out", "On the backup, choose \"a backup for my first server\"")),
     command="musiplex-cloud pair")
step("Keep it up to date",
     "About once a month, paste this line into Termux. Your accounts and songs stay. For Continue with Google, see GOOGLE.md in Musiplex's Linux/cloud folder.",
     sc("terminal", "Termux", ("cmd", "cd ~/Musiplex && git pull && bash Linux/cloud/setup-android.sh"), ("out", "Already up to date."), ("ok", "Musiplex Online is running on this device.")),
     command="cd ~/Musiplex && git pull && bash Linux/cloud/setup-android.sh")

# ---- a Linux computer at home (the Linux-Server.run download)
S = GUIDES["linux"]
step("What you need",
     "A Linux computer that can stay on at home: a spare PC, a laptop or a Raspberry Pi, with Ubuntu, Debian, Linux Mint, Raspberry Pi OS, CachyOS, Arch, Manjaro, EndeavourOS or Fedora. A cable to the router is best. Your router's password, usually on its sticker. About 20 minutes. It's free, and nothing asks for a card.",
     sc("terminal", "Your Linux computer", ("ok", "✓ Stays on, plugged in"), ("ok", "✓ On your home network"), ("ok", "✓ Ubuntu, Debian, Mint, CachyOS, Arch or Fedora"), ("ok", "✓ Free space for music")))
tailscale("the Linux computer", ("ok", "✓ Nothing to set on the router"))
step("Check your internet allows it",
     "On your home network, open api.ipify.org and note the number. Then open your router's page (often 192.168.1.1 or 192.168.0.1) and find its WAN or Internet IP. The same number means you're fine. A different one means your provider shares one address between homes (CGNAT): ask them for a public IPv4 address first.",
     sc("browser", "api.ipify.org", ("big", "203.0.113.7"), ("out", "Router › WAN IP: 203.0.113.7"), ("ok", "Same number ✓")),
     link="https://api.ipify.org", label="Open api.ipify.org")
step("Get a free address",
     "On any device, open duckdns.org and sign in (Google is fine). Type a name such as yourname-music and tap add domain. Keep the page open: the installer asks for the name and the token at the top. The token is like a password, so don't share it.",
     sc("browser", "duckdns.org", ("out", "token: a1b2c3d4-…"), ("hl", "yourname-music  .duckdns.org"), ("btn", "add domain")),
     link="https://www.duckdns.org", label="Open duckdns.org")
step("Download the server",
     "On the Linux computer, open Musiplex's download page and, under Assets, click the file ending in Linux-Server.tar.gz. In your Downloads folder, right-click it and choose Extract › Extract archive here (or just Extract). You get a folder called Musiplex Server.",
     sc("browser", "github.com/Mozaix/Musiplex/releases", ("out", "▾ Assets"), ("out", "Musiplex-…-Android.apk"), ("hl", "Musiplex-…-Linux-Server.tar.gz"), ("out", "Musiplex-…-Linux-Server.run")),
     link="https://github.com/Mozaix/Musiplex/releases/latest", label="Open the download page")
step("Open the setup",
     "In that folder, double-click Set Up Musiplex Server. The Musiplex Server window opens and asks everything there: no terminal. Choose Yes, my first server. (If double-clicking only shows text, open a terminal in that folder and type the line below.)",
     sc("browser", "Musiplex Server", ("big", "Is this your first Musiplex server?"), ("hl", "Yes, my first (or only) server"), ("out", "No, a backup for my first server")),
     command="bash musiplex-server.run")
step("Your address and account",
     "Paste the DuckDNS name and token, then pick a name and password for you. You'll be the owner, who can invite people. Your email is optional, for Continue with Google. On a laptop, leave Keep this laptop awake on and keep it plugged in. Press Set It Up: your computer asks for its password once, in its own box.",
     sc("browser", "Musiplex Server", ("field", "yourname-music"), ("field", "Your DuckDNS token"), ("field", "sam"), ("btn", "Set It Up")))
step("Set up the router",
     "At the end it shows this computer's address and two ports. On the router's page: reserve that address for this computer (DHCP reservation or Static IP), then forward TCP 80 and TCP 443 to it, to the ports shown (usually 80 and 443). Don't use DMZ or UPnP.",
     sc("router", "Router › Forward Rules › Port Mapping", ("field", "Internal host: 192.168.1.40"), ("hl", "TCP  80 → 80"), ("hl", "TCP  443 → 443"), ("btn", "Apply")))
step("Check it from outside",
     "On your phone, turn Wi‑Fi off and open https://yourname-music.duckdns.org (with your name). You should see the Musiplex sign-in with a padlock. If not, wait a minute, or run the line below on the server to fetch the certificate again.",
     sc("browser", "🔒 yourname-music.duckdns.org", ("big", "Musiplex"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")),
     command="sudo systemctl restart musiplex-caddy")
step("Sign in everywhere",
     "iPhone and iPad: menu › Musiplex Online. Mac: Settings › Musiplex Online, then Send My Library (songs and playlists). Windows and Linux: menu › Musiplex Online, then Settings › Send My Library. Android: menu › Musiplex Online. Any browser: open your address. To add someone: Settings › Account › Invite Someone.",
     sc("phone", "Musiplex › Musiplex Online", ("field", "yourname-music.duckdns.org"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")))
step("Add a backup server (optional)",
     "An Android device, a Windows PC, a Mac or another Linux computer can keep a copy of everything and take over by itself when this one is off. Open Musiplex Server here and press Add a Backup: it shows a pairing code. On the other one, run its setup, choose a backup and type the code. With router ports, then forward one more port on the router: TCP 8444 → the backup's address and the port it shows. Add more the same way: each gets the next port (8445, 8446 …). With Tailscale there are no ports to set. With router ports, both have to be on the same home network; with Tailscale they can be anywhere.",
     sc("browser", "Musiplex Server", ("btn", "Add a Backup"), ("out", "Type this on the backup (works for an hour):"), ("hl", "7K3Q-D2XM-9APB-40RT")),
     command="sudo musiplex-cloud pair")
step("Your server's app",
     "Search for Musiplex Server in your app menu at any time. It shows whether the server is running, whether the backup answers, and warns you if this computer's address changed (another Wi‑Fi, for example). It also has buttons to restart, invite someone or add a backup. Under Protection from the internet, it shows that every port Musiplex doesn't use is blocked from outside. The server itself runs in the background, even with the window closed and after a restart.",
     sc("browser", "Musiplex Server", ("ok", "● Running"), ("out", "Your backup answers. Last copied: 12 s ago."), ("btn", "Invite Someone")))
step("Keep it up to date",
     "Open Musiplex Server: when there's a new Musiplex, it says so under Updates. Press Download and Install: it gets it from GitHub and installs it. Your accounts, songs and settings stay.",
     sc("browser", "Musiplex Server › Updates", ("big", "Musiplex 3.4 is out"), ("out", "Your accounts, songs and settings stay."), ("btn", "Download and Install")))

# ---- a Windows PC at home (Musiplex Server, in the Windows download)
S = GUIDES["windows"]
step("What you need",
     "A Windows 10 or 11 PC that can stay on at home: a desktop or a laptop that stays plugged in. A cable to the router is best. Your router's password, usually on its sticker. About 15 minutes. It's free, and nothing asks for a card.",
     sc("browser", "Your Windows PC", ("ok", "✓ Stays on, plugged in"), ("ok", "✓ On your home network"), ("ok", "✓ Windows 10 or 11"), ("ok", "✓ Free space for music")))
tailscale("the PC", ("ok", "✓ Nothing to set on the router"))
step("Check your internet allows it",
     "On your home network, open api.ipify.org and note the number. Then open your router's page (often 192.168.1.1 or 192.168.0.1) and find its WAN or Internet IP. The same number means you're fine. A different one means your provider shares one address between homes (CGNAT): ask them for a public IPv4 address first.",
     sc("browser", "api.ipify.org", ("big", "203.0.113.7"), ("out", "Router › WAN IP: 203.0.113.7"), ("ok", "Same number ✓")),
     link="https://api.ipify.org", label="Open api.ipify.org")
step("Get a free address",
     "On any device, open duckdns.org and sign in (Google is fine). Type a name such as yourname-music and click add domain. Keep the page open: the setup asks for the name and the token at the top. The token is like a password, so don't share it.",
     sc("browser", "duckdns.org", ("out", "token: a1b2c3d4-…"), ("hl", "yourname-music  .duckdns.org"), ("btn", "add domain")),
     link="https://www.duckdns.org", label="Open duckdns.org")
step("Download and install",
     "On the PC, open Musiplex's download page and, under Assets, click the file ending in Windows-Setup.exe. Open it. If Windows says it protected your PC, click More info, then Run anyway. Choose Musiplex and Musiplex Server, and at the end leave Set up Musiplex Server ticked.",
     sc("browser", "Musiplex Setup", ("out", "○ Musiplex and Workload"), ("out", "○ Musiplex only"), ("hl", "◉ Musiplex and Musiplex Server"), ("btn", "Install")),
     link="https://github.com/Mozaix/Musiplex/releases/latest", label="Open the download page")
step("Your address and account",
     "The Musiplex Server window opens. Paste the DuckDNS name and token, then pick a name and password for you. You'll be the owner, who can invite people. Your email is optional, for Continue with Google. On a laptop, leave Keep this laptop awake on. Press Set It Up. No administrator password is needed.",
     sc("browser", "Musiplex Server", ("field", "yourname-music"), ("field", "Your DuckDNS token"), ("field", "sam"), ("btn", "Set It Up")))
step("Let it through the firewall",
     "When Windows asks whether to let Caddy (the part that does HTTPS) and Musiplex through its firewall, tick both Private and Public networks and click Allow. Without it, nobody outside your home can reach your server.",
     sc("browser", "Windows Security", ("big", "Allow Caddy on these networks?"), ("ok", "☑ Private networks"), ("ok", "☑ Public networks"), ("btn", "Allow")))
step("Set up the router",
     "At the end the window shows this PC's address and two ports. On the router's page: reserve that address for this PC (DHCP reservation or Static IP), then forward TCP 80 and TCP 443 to it, to the ports shown (usually 80 and 443). Don't use DMZ or UPnP.",
     sc("router", "Router › Forward Rules › Port Mapping", ("field", "Internal host: 192.168.1.40"), ("hl", "TCP  80 → 80"), ("hl", "TCP  443 → 443"), ("btn", "Apply")))
step("Check it from outside",
     "On your phone, turn Wi‑Fi off and open https://yourname-music.duckdns.org (with your name). You should see the Musiplex sign-in with a padlock. The first time can take a minute while it gets its certificate. If not, open Musiplex Server and press Restart.",
     sc("browser", "🔒 yourname-music.duckdns.org", ("big", "Musiplex"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")))
step("Sign in everywhere",
     "iPhone and iPad: menu › Musiplex Online. Mac: Settings › Musiplex Online, then Send My Library (songs and playlists). Windows and Linux: menu › Musiplex Online, then Settings › Send My Library. Android: menu › Musiplex Online. Any browser: open your address. To add someone: Settings › Account › Invite Someone.",
     sc("phone", "Musiplex › Musiplex Online", ("field", "yourname-music.duckdns.org"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")))
step("Your server's app",
     "Open Musiplex Server from the Start menu at any time. It shows whether the server is running, and has buttons to restart it and to invite someone. The server itself runs in the background whenever you're signed in to Windows, even with the window closed. For a backup that takes over when this PC is off, press Add a Backup and type its code in the setup on another PC, a Mac, a Linux computer or an Android device. You can have two backups, three servers in all, and any of them can be the first.",
     sc("browser", "Musiplex Server", ("ok", "● Running"), ("out", "Address: https://yourname-music.duckdns.org"), ("btn", "Invite Someone")))
step("Keep it up to date",
     "Open Musiplex Server: when there's a new Musiplex, it says so under Updates. Press Download and Install: it gets the newest installer from GitHub and opens it. Your accounts, songs and settings stay.",
     sc("browser", "Musiplex Server › Updates", ("big", "Musiplex 3.4 is out"), ("out", "Your accounts, songs and settings stay."), ("btn", "Download and Install")))

# ---- a Mac at home (4.4)
S = GUIDES["mac"]
step("What you need",
     "A Mac that can stay on at home, best one that stays plugged in, such as a Mac mini or an iMac. A MacBook works with its lid open, or closed with a screen connected. About 15 minutes. It's free, and nothing asks for a card. This is a separate app from Musiplex: the Mac app plays your music, Musiplex Server makes it reachable from anywhere.",
     sc("browser", "Your Mac", ("ok", "✓ Stays on, plugged in"), ("ok", "✓ On your home network"), ("ok", "✓ Free space for music")))
tailscale("the Mac", ("ok", "✓ Nothing to set on the router"))
step("Check your internet allows it",
     "Only for router ports. On your home network, open api.ipify.org and note the number. Then open your router's page (often 192.168.1.1 or 192.168.0.1) and find its WAN or Internet IP. The same number means you're fine. A different one means your provider shares one address between homes (CGNAT): use Tailscale instead, or ask them for a public IPv4 address.",
     sc("browser", "api.ipify.org", ("big", "203.0.113.7"), ("out", "Router › WAN IP: 203.0.113.7"), ("ok", "Same number ✓")),
     link="https://api.ipify.org", label="Open api.ipify.org")
step("Get a free address",
     "Only for router ports. Open duckdns.org and sign in (Google is fine). Type a name such as yourname-music and click add domain. Keep the page open: the setup asks for the name and the token at the top. The token is like a password, so don't share it.",
     sc("browser", "duckdns.org", ("out", "token: a1b2c3d4-…"), ("hl", "yourname-music  .duckdns.org"), ("btn", "add domain")),
     link="https://www.duckdns.org", label="Open duckdns.org")
step("Download and open it",
     "On Musiplex's download page, under Assets, click the file that starts with Musiplex-Server and ends in Mac-Apple-Silicon.zip (or Mac-Intel.zip on an older Mac: Apple menu › About This Mac says which chip you have). Drag Musiplex Server into Applications and open it. If your Mac says it can't check it, open System Settings › Privacy & Security, scroll down and click Open Anyway.",
     sc("browser", "github.com/Mozaix/Musiplex/releases", ("out", "▾ Assets"), ("hl", "Musiplex-Server-…-Mac-Apple-Silicon.zip"), ("out", "Musiplex-Server-…-Mac-Intel.zip")),
     link="https://github.com/Mozaix/Musiplex/releases/latest", label="Open the download page")
step("Set it up",
     "The setup opens in your browser. Choose whether this is your first server or a backup, and router ports or Tailscale. Then pick a name and password for you: you'll be the owner, who can invite people. Press Set It Up. No administrator password is needed. If your Mac asks about its firewall, choose Allow.",
     sc("browser", "Musiplex Server", ("hl", "◉ Yes, my first (or only) server"), ("field", "sam"), ("field", "Password"), ("btn", "Set It Up")))
step("Set up the router",
     "Only for router ports. At the end the setup shows this Mac's address and two ports. On the router's page: reserve that address for this Mac (DHCP reservation or Static IP), then forward TCP 80 and TCP 443 to it, to the ports shown. Don't use DMZ or UPnP. Then, on your phone with Wi‑Fi off, open your address: you should see the sign-in with a padlock.",
     sc("router", "Router › Forward Rules › Port Mapping", ("field", "Internal host: 192.168.1.40"), ("hl", "TCP  80 → 80"), ("hl", "TCP  443 → 443"), ("btn", "Apply")))
step("Sign in everywhere",
     "iPhone and iPad: menu › Musiplex Online. Mac: Settings › Musiplex Online, then Send My Library (songs and playlists). Windows and Linux: menu › Musiplex Online, then Settings › Send My Library. Android: menu › Musiplex Online. To add someone: Settings › Account › Invite Someone.",
     sc("phone", "Musiplex › Musiplex Online", ("field", "yourname-music.duckdns.org"), ("field", "Name or email"), ("field", "Password"), ("btn", "Sign In")))
step("Add a backup server (optional)",
     "In Musiplex Server, press Add a Backup. On the other device (a Mac, a PC, a Linux computer or an Android device), run its setup, choose a backup for my first server and type the code. It keeps a copy of everything and takes over when this Mac is off. You can have two backups.",
     sc("browser", "Musiplex Server › Add a Backup", ("big", "K7QX-2M9D-TR4H-…"), ("out", "Works for an hour"), ("ok", "✓ Copies everything by itself")))
step("Keep it up to date",
     "Open Musiplex Server from Applications at any time: it shows whether the server is running, and says so when there's a new version. Press Download and Install, then drag the new app into Applications, over the old one. Your accounts, songs and settings stay.",
     sc("browser", "Musiplex Server › Updates", ("big", "A new Musiplex is out"), ("out", "Your accounts, songs and settings stay."), ("btn", "Download and Install")))

if __name__ == "__main__":
    if sys.argv[1:] == ["js"]:
        print("const SERVER_GUIDE = " + json.dumps(GUIDES, ensure_ascii=False, separators=(",", ":")) + ";")
    else:
        q = lambda s: "nil" if s is None else json.dumps(s, ensure_ascii=False)
        out = ["// Made by Linux/cloud/guide_steps.py (with SERVER_GUIDE in Client/musiplex.html): change it there.", "",
               "extension ServerGuide {"]
        for name, steps in GUIDES.items():
            out.append(f"    static let {name}: [GuideStep] = [")
            for st in steps:
                lines = ", ".join(f".init(.{l['s']}, {q(l['t'])})" for l in st["scene"]["lines"])
                out.append(f"        GuideStep(title: {q(st['title'])},\n                  body: {q(st['body'])},\n"
                           f"                  command: {q(st['command'])}, link: {q(st['link'])}, linkLabel: {q(st['label'])},\n"
                           f"                  scene: GuideScene(kind: .{st['scene']['kind']}, bar: {q(st['scene']['bar'])}, lines: [{lines}])),")
            out.append("    ]")
        out += ["}", ""]
        print("\n".join(out))
