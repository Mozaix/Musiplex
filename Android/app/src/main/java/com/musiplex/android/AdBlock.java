package com.musiplex.android;

import android.content.Context;
import android.content.SharedPreferences;
import android.net.Uri;

import org.json.JSONObject;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.FileInputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Locale;
import java.util.Set;

/**
 * The browser's ad blocker (4.3), like the Mac's: EasyList, the list most ad blockers use. The phone gets it
 * itself, once a week, and keeps two things from it: the addresses of advertisers, and the names of ad boxes to
 * hide. Until it's there, a short built-in list does it.
 */
final class AdBlock {
    private static final String LIST = "https://easylist.to/easylist/easylist.txt";
    private static final String[] KNOWN = {"doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com",
            "googletagmanager.com", "googletagservices.com", "adservice.google.com", "amazon-adsystem.com", "adnxs.com", "adsrvr.org",
            "taboola.com", "outbrain.com", "criteo.com", "criteo.net", "pubmatic.com", "rubiconproject.com", "openx.net",
            "casalemedia.com", "scorecardresearch.com", "quantserve.com", "moatads.com", "adform.net", "smartadserver.com", "yieldmo.com",
            "media.net", "zedo.com", "propellerads.com", "popads.net", "popcash.net", "adsterra.com", "exoclick.com", "juicyads.com",
            "hilltopads.net", "onclickads.net", "trafficjunky.net", "mgid.com", "revcontent.com", "hotjar.com", "mouseflow.com",
            "fullstory.com", "ads-twitter.com", "analytics.twitter.com", "bat.bing.com", "clarity.ms", "adcolony.com", "applovin.com",
            "unityads.unity3d.com", "chartbeat.com", "mixpanel.com", "onesignal.com", "pushwoosh.com", "a-ads.com", "coinzilla.com",
            "bidvertiser.com", "adcash.com"};

    private static volatile Set<String> hosts = known(), allowed = new HashSet<>();
    /** A script that hides ad boxes on a page. */
    private static volatile String hide = "";
    private static boolean started = false;

    private static Set<String> known() {
        Set<String> s = new HashSet<>();
        for (String h : KNOWN) s.add(h);
        return s;
    }

    static boolean on(Context c) { return prefs(c).getBoolean("adblock", true); }
    static void set(Context c, boolean on) { prefs(c).edit().putBoolean("adblock", on).apply(); }
    private static SharedPreferences prefs(Context c) { return c.getSharedPreferences("browser", Context.MODE_PRIVATE); }

    /** Reads the list (and gets a new one when it's a week old), away from the screen's thread. */
    static synchronized void start(Context ctx) {
        if (started) return;
        started = true;
        Context c = ctx.getApplicationContext();
        new Thread(() -> {
            File f = new File(c.getCacheDir(), "easylist.txt");
            if (f.exists()) read(f);
            if (!f.exists() || System.currentTimeMillis() - f.lastModified() > 7L * 86400_000L) {
                if (fetch(f)) read(f); else synchronized (AdBlock.class) { started = false; }     // no internet: next time
            }
        }, "adblock").start();
    }

    private static boolean fetch(File f) {
        File part = new File(f.getPath() + ".part");
        try {
            HttpURLConnection u = (HttpURLConnection) new URL(LIST).openConnection();
            u.setConnectTimeout(10000);
            u.setReadTimeout(30000);
            u.setRequestProperty("User-Agent", "Mozilla/5.0");
            if (u.getResponseCode() != 200) return false;
            try (InputStream in = u.getInputStream(); FileOutputStream out = new FileOutputStream(part)) {
                byte[] b = new byte[65536];
                int n;
                while ((n = in.read(b)) > 0) out.write(b, 0, n);
            }
            return part.length() > 100_000 && part.renameTo(f);
        } catch (Exception e) {
            return false;
        } finally {
            part.delete();
        }
    }

    private static void read(File f) {
        Set<String> block = known(), free = new HashSet<>(), shown = new HashSet<>();
        StringBuilder css = new StringBuilder();
        try {
            // Boxes that must stay on some sites are left alone everywhere: this blocker doesn't know one site from another.
            try (BufferedReader r = reader(f)) {
                String l;
                while ((l = r.readLine()) != null) { int i = l.indexOf("#@#"); if (i >= 0) shown.add(l.substring(i + 3)); }
            }
            try (BufferedReader r = reader(f)) {
                String l;
                while ((l = r.readLine()) != null) {
                    if (l.startsWith("##")) {
                        String s = l.substring(2);
                        if (!shown.contains(s) && !s.contains(":-abp") && !s.contains("{") && !s.startsWith("+js")) css.append(s).append("{display:none!important}\n");
                    } else if (l.startsWith("||")) {
                        String h = host(l.substring(2));
                        if (h != null) block.add(h);
                    } else if (l.startsWith("@@||")) {
                        String h = host(l.substring(4));
                        if (h != null) free.add(h);
                    }
                }
            }
        } catch (Exception e) {
            return;
        }
        if (block.size() < 1000) return;
        hosts = block;
        allowed = free;
        hide = "(function(){if(window.__mpx)return;window.__mpx=1;var s=document.createElement('style');s.textContent=" + JSONObject.quote(css.toString())
                + ";(document.head||document.documentElement).appendChild(s)})()";
    }

    private static BufferedReader reader(File f) throws Exception {
        return new BufferedReader(new InputStreamReader(new FileInputStream(f), StandardCharsets.UTF_8), 65536);
    }

    /** "ads.example.com^$third-party" → the host; null for rules about part of a site, or only some of it. */
    static String host(String rule) {
        int end = rule.indexOf('^');
        if (end <= 0) return null;
        String rest = rule.substring(end + 1);
        if (!rest.isEmpty() && !rest.equals("$third-party") && !rest.equals("$popup") && !rest.equals("$third-party,popup")
                && !rest.equals("$popup,third-party") && !rest.equals("$all")) return null;
        String h = rule.substring(0, end);
        for (int i = 0; i < h.length(); i++) {
            char c = h.charAt(i);
            if (!(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-')) return null;
        }
        return h.indexOf('.') > 0 ? h : null;
    }

    /** Whether this address belongs to an advertiser; `page` is the site you're on (its own parts are never blocked). */
    static boolean blocks(Uri u, String page) {
        String h = u == null || u.getHost() == null ? "" : u.getHost().toLowerCase(Locale.ROOT);
        if (h.isEmpty() || page != null && (h.equals(page) || h.endsWith("." + page) || page.endsWith("." + h))) return false;
        for (String d = h; d.indexOf('.') > 0; d = d.substring(d.indexOf('.') + 1)) {
            if (allowed.contains(d)) return false;
            if (hosts.contains(d)) return true;
        }
        return false;
    }

    static String hideScript() { return hide; }

    private AdBlock() {}
}
