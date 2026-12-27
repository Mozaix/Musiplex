package com.musiplex.android;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.HashSet;

/**
 * Updates from GitHub: is there a newer release, and install it over this one. Only GitHub is
 * contacted and nothing about you or the phone is sent. The download must be Musiplex, newer,
 * and signed with the same key as this copy; Android then asks you before installing.
 */
class Updater {
    private static final String RELEASES = "https://api.github.com/repos/Mozaix/Musiplex/releases/latest";
    private static final String FILES = "https://github.com/Mozaix/Musiplex/releases/download/";
    private static String asset;          // from our own check, never from the page
    private static String digest = "";    // GitHub's fingerprint of that file (4.2)

    interface Tell { void now(JSONObject state); }

    private static HttpURLConnection open(String url) throws Exception {
        HttpURLConnection c = (HttpURLConnection) new URL(url).openConnection();
        c.setConnectTimeout(8000);
        c.setReadTimeout(30000);
        c.setRequestProperty("User-Agent", "Musiplex-Updater");   // Android's own names the phone's model
        return c;
    }

    private static JSONObject state(String name) throws Exception {
        return new JSONObject().put("state", name);
    }

    private static void fail(Tell tell, String why) {
        try { tell.now(state("error").put("error", why)); } catch (Exception ignored) {}
    }

    /** True when version a is newer than b ("2.10" > "2.9.1"). */
    static boolean newer(String a, String b) {
        String[] x = a.replaceAll("[^0-9.]", "").split("\\."), y = b.replaceAll("[^0-9.]", "").split("\\.");
        for (int i = 0; i < Math.max(x.length, y.length); i++) {
            int m = i < x.length && !x[i].isEmpty() ? Integer.parseInt(x[i]) : 0, n = i < y.length && !y[i].isEmpty() ? Integer.parseInt(y[i]) : 0;
            if (m != n) return m > n;
        }
        return false;
    }

    static void check(Context ctx, Tell tell) {
        try {
            String mine = ctx.getPackageManager().getPackageInfo(ctx.getPackageName(), 0).versionName;
            HttpURLConnection c = open(RELEASES);
            c.setRequestProperty("Accept", "application/vnd.github+json");
            JSONObject rel;
            try (InputStream in = c.getInputStream()) {
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                byte[] buf = new byte[16384];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                rel = new JSONObject(new String(out.toByteArray(), StandardCharsets.UTF_8));
            } finally {
                c.disconnect();
            }
            String latest = rel.optString("tag_name").replaceFirst("^v", "");
            asset = null;
            JSONArray files = rel.optJSONArray("assets");
            for (int i = 0; files != null && i < files.length(); i++) {
                String name = files.getJSONObject(i).optString("name"), url = files.getJSONObject(i).optString("browser_download_url");
                if (name.startsWith("Musiplex-") && name.endsWith("-Android.apk") && url.startsWith(FILES)) {
                    asset = url;
                    digest = files.getJSONObject(i).optString("digest");
                }
            }
            tell.now(state("checked").put("current", mine).put("latest", latest).put("newer", asset != null && newer(latest, mine))
                    .put("page", rel.optString("html_url")));
        } catch (Exception e) {
            fail(tell, "Couldn't reach GitHub.");
        }
    }

    static void install(Context ctx, Tell tell) {
        if (asset == null) { fail(tell, "Check for updates again."); return; }
        if (!ctx.getPackageManager().canRequestPackageInstalls()) {
            try { tell.now(state("allow")); } catch (Exception ignored) {}
            return;
        }
        File apk = new File(ctx.getCacheDir(), "update.apk");
        try {
            HttpURLConnection c = open(asset);
            long total = c.getContentLengthLong(), got = 0, shown = 0;
            java.security.MessageDigest seen = java.security.MessageDigest.getInstance("SHA-256");
            try (InputStream in = c.getInputStream(); FileOutputStream out = new FileOutputStream(apk)) {
                byte[] buf = new byte[131072];
                int n;
                while ((n = in.read(buf)) > 0) {
                    out.write(buf, 0, n);
                    seen.update(buf, 0, n);
                    got += n;
                    if (total > 0 && got - shown > total / 25) {
                        shown = got;
                        tell.now(state("downloading").put("progress", (double) got / total));
                    }
                }
            } finally {
                c.disconnect();
            }
            StringBuilder hex = new StringBuilder();
            for (byte b : seen.digest()) hex.append(String.format("%02x", b));
            if (digest.startsWith("sha256:") && !digest.substring(7).equalsIgnoreCase(hex.toString())) throw new Exception("not the file GitHub listed");
            PackageManager pm = ctx.getPackageManager();
            PackageInfo fresh = info(pm, apk.getPath(), true), mine = info(pm, ctx.getPackageName(), false);
            if (fresh == null || !ctx.getPackageName().equals(fresh.packageName)) throw new Exception("not Musiplex");
            // (Some phones can't read a file's signature; Android checks it again anyway.)
            if (signers(fresh).length > 0 && !new HashSet<>(Arrays.asList(signers(fresh))).equals(new HashSet<>(Arrays.asList(signers(mine))))) {
                apk.delete();
                tell.now(state("key"));
                return;
            }
            PackageInstaller installer = pm.getPackageInstaller();
            PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
            params.setAppPackageName(ctx.getPackageName());
            params.setSize(apk.length());
            int id = installer.createSession(params);
            try (PackageInstaller.Session session = installer.openSession(id)) {
                try (InputStream in = new FileInputStream(apk); OutputStream out = session.openWrite("musiplex", 0, apk.length())) {
                    byte[] buf = new byte[131072];
                    int n;
                    while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                    session.fsync(out);
                }
                int flags = PendingIntent.FLAG_UPDATE_CURRENT | (Build.VERSION.SDK_INT >= 31 ? PendingIntent.FLAG_MUTABLE : 0);
                session.commit(PendingIntent.getBroadcast(ctx, id, new Intent(ctx, Result.class), flags).getIntentSender());
            }
            apk.delete();
            tell.now(state("installing"));
        } catch (Exception e) {
            apk.delete();
            fail(tell, "The update didn't download properly. Try again.");
        }
    }

    @SuppressWarnings("deprecation")
    private static PackageInfo info(PackageManager pm, String what, boolean file) throws Exception {
        int flags = Build.VERSION.SDK_INT >= 28 ? PackageManager.GET_SIGNING_CERTIFICATES : PackageManager.GET_SIGNATURES;
        return file ? pm.getPackageArchiveInfo(what, flags) : pm.getPackageInfo(what, flags);
    }

    @SuppressWarnings("deprecation")
    private static Signature[] signers(PackageInfo p) {
        Signature[] s = Build.VERSION.SDK_INT >= 28 ? (p.signingInfo == null ? null : p.signingInfo.getApkContentsSigners()) : p.signatures;
        return s == null ? new Signature[0] : s;
    }

    /** What Android says about the install: it wants your OK, or it didn't go through. */
    public static class Result extends BroadcastReceiver {
        @Override
        @SuppressWarnings("deprecation")
        public void onReceive(Context ctx, Intent intent) {
            int status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
            if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
                Intent ask = intent.getParcelableExtra(Intent.EXTRA_INTENT);
                if (ask != null) ctx.startActivity(ask.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            } else if (status != PackageInstaller.STATUS_SUCCESS && MainActivity.current != null) {
                String why = status == PackageInstaller.STATUS_FAILURE_ABORTED ? "Not updated." : "Android couldn't install the update.";
                try { MainActivity.current.updateState(state("error").put("error", why)); } catch (Exception ignored) {}
            }
        }
    }
}
