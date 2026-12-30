# Your server over Tailscale: no ports on your router

Since 4.4, a Musiplex server can be reached in two ways. The setup asks which one you want.

| | Ports on your router | Tailscale |
| --- | --- | --- |
| On the router | two ports, and one more for each backup | nothing |
| Address | a free `yourname.duckdns.org`, with HTTPS | the server's own `100.x.y.z` Tailscale address |
| Who can reach it | anyone who knows the address and has an account | only devices signed in to your Tailscale |
| Your provider shares one address between homes (CGNAT) | doesn't work | works |
| Servers in different homes | no, all in one home | yes |
| Continue with Google | yes | no: use your name and password |
| In a browser on someone else's computer | yes | no |

[Tailscale](https://tailscale.com) is a private network between your own devices. It's free for personal use.
It encrypts everything between them, so the server answers with plain `http://` inside it, and on no other address.

## Set it up

1. Install Tailscale on the server (Android, Linux, Windows or Mac) and on every device you listen on, and sign
   in to the same account everywhere: <https://tailscale.com/download>.
2. Run the server's setup and choose **Tailscale** when it asks how your devices reach it. There's no DuckDNS name
   to get and nothing to set on the router.
3. In Musiplex on your devices, open **Musiplex Online** and type the address that the setup shows, such as
   `100.101.102.103`.

Leave Tailscale on, on the server and on your devices. On a computer, let it start by itself.

## Two or three servers

Press **Add a Backup** on the first server (`musiplex-cloud pair` in Termux) and type the code in the setup on the
next one. Choose Tailscale there too. The code is a bit longer than the one for a home network, because the first
server's Tailscale address is in it. The servers can be of any kind, in any order: see [BACKUP.md](BACKUP.md).

## Someone else

People you invite need to reach your server's Tailscale address: share that one device with them from
[Tailscale's admin page](https://login.tailscale.com/admin/machines) (the device's menu › **Share**). To invite
people without that, use router ports.
