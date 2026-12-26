# Continue with Google

Optional. It lets people sign in to your Musiplex Online with their Google account instead of a
password. You set it up once, in Google Cloud. It's free, and Google doesn't ask for a card.
It takes about 10 minutes.

Accounts are still invite-only:

- A Google account gets in only if it's **linked to an existing Musiplex account**, or the person
  has an **invite code** from you.
- Musiplex asks Google only for the email address. It never sees anyone's Google password, and it
  doesn't keep any Google keys.

You need your Musiplex address first, e.g. `https://yourname-music.duckdns.org` (see
[ANDROID.md](ANDROID.md) or [README.md](README.md)). Below, replace `YOUR-ADDRESS` with it,
without `https://`.

## 1. Make a Google Cloud project

1. Open <https://console.cloud.google.com> and sign in with your Google account. Agree to the
   terms if it asks.
2. Click the project picker at the top › **New project**. Name it `Musiplex` › **Create**. Then
   make sure it's selected at the top.

## 2. Describe the sign-in screen

1. Menu (☰) › **APIs & Services** › **OAuth consent screen**. This opens *Google Auth Platform*.
   Click **Get started**.
2. **App name:** `Musiplex`. **User support email:** your email.
3. **Audience:** **External**.
4. **Contact information:** your email. Agree to the policy › **Create**.
5. Open **Branding** › **Authorized domains** › **Add domain**, enter `YOUR-ADDRESS`
   (e.g. `yourname-music.duckdns.org`) › **Save**.
6. Open **Audience** › **Publish app** › **Confirm**. Musiplex only asks for the email address, so
   Google doesn't need to review it.
   - Prefer not to publish? Leave it in *Testing* and add each person's Gmail address under **Test
     users** (up to 100). Only those people can use Continue with Google.

## 3. Make the sign-in key

1. Open **Clients** › **Create client**.
2. **Application type:** *Web application*. **Name:** `Musiplex server`.
3. Under **Authorized redirect URIs**, click **Add URI** and enter exactly:

   ```
   https://YOUR-ADDRESS/account/google/back
   ```

   With backup servers ([BACKUP.md](BACKUP.md)), add each one's address as another URI (8444, 8445…):
   `https://YOUR-ADDRESS:8444/account/google/back`.

4. Click **Create**. Copy the **Client ID** and **Client secret** now. Google may not show the
   secret again. Treat the secret like a password.

## 4. Give them to your server

On the server (Termux on your Android device, or SSH on a Linux server):

```sh
musiplex-cloud google
```

Paste the Client ID, then the Client secret. The secret doesn't show as you paste it. It's on
straight away; there's nothing to restart.

## 5. Link your own account

Either:

- In a browser at your address: Settings › Account › **Link Google**, or
- on the server: `musiplex-cloud email YOURNAME you@gmail.com`

From then on, every device shows **Continue with Google**, and you can also type your email instead
of your name with your password.

## For people you invite

They open your address (or the Musiplex app), tap **I have an invite code**, type the code, then
tap **Continue with Google**. Their account's name comes from their email. Later, they can add a
password with Settings › Account › **Set a Password**, if they like.

## Where it works

| Device | Continue with Google |
|---|---|
| Any browser at your address | ✓ |
| iPhone / iPad app | ✓ (a Google sheet opens inside the app) |
| Mac app (Settings › Musiplex Online) | ✓ |
| Android app | ✓ (opens the phone's browser, then comes back) |
| Windows app | Use the address in a browser |

## Turning it off

```sh
musiplex-cloud google off
```

Everyone then signs in with their name or email and password. To remove the key altogether,
delete the client in Google Cloud › Clients.

## Something's wrong

- **"redirect_uri_mismatch" from Google.** The address in step 3 doesn't exactly match your
  server's address. Check it with `musiplex-cloud address`, which prints it. It must be `https`,
  with no `/` at the end before `/account/google/back`.
- **"Access blocked" or "not a test user".** The app is still in Testing. Publish it (step 2.6),
  or add that person as a test user.
- **"No account here uses …@gmail.com yet".** That Google account isn't linked. Link it (step 5),
  or, for someone new, they need an invite code first.
- **Google refuses your authorized domain.** Skip step 2.5, leave the app in Testing (step 2.6),
  and add each person as a test user.
