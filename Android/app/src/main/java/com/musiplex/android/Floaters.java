package com.musiplex.android;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import android.os.Build;
import android.os.Environment;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.net.URLEncoder;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The phone's Floaters folder (Music › Floaters), like Documents › Songs › Floaters on the Mac
 * and Windows. Songs put there, shared to Musiplex or downloaded in the browser are sent to the
 * server's Floaters on Wi-Fi, so they join the library on every device. Each is then kept with
 * this phone's downloads, so it still plays offline and isn't stored twice.
 */
final class Floaters {
    static final Set<String> AUDIO = new HashSet<>(Arrays.asList(
            "mp3", "m4a", "mp4", "aac", "wav", "aif", "aiff", "flac", "ogg", "opus", "caf"));

    private final MainActivity app;
    private final ExecutorService one = Executors.newSingleThreadExecutor();
    /** "name|size" of songs already sent that couldn't be moved out of the folder. */
    private final SharedPreferences sent;
    /** File path → "sending:0.4" or "failed". */
    private final Map<String, String> status = new ConcurrentHashMap<>();
    private volatile String uploadURL;
    private volatile boolean busy;

    Floaters(MainActivity app) {
        this.app = app;
        sent = app.getSharedPreferences("floaters", Context.MODE_PRIVATE);
    }

    static File folder() {
        return new File(Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC), "Floaters");
    }

    /** Songs shared to Musiplex wait here (no storage permission needed). */
    File inbox() {
        File d = new File(app.getFilesDir(), "floaters-in");
        d.mkdirs();
        return d;
    }

    static boolean isAudio(String name) {
        int dot = name.lastIndexOf('.');
        return dot > 0 && AUDIO.contains(name.substring(dot + 1).toLowerCase(Locale.ROOT));
    }

    boolean allowed() {
        if (Build.VERSION.SDK_INT >= 33) return app.checkSelfPermission(Manifest.permission.READ_MEDIA_AUDIO) == PackageManager.PERMISSION_GRANTED;
        return app.checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED;
    }

    String[] permissions() {
        if (Build.VERSION.SDK_INT >= 33) return new String[]{Manifest.permission.READ_MEDIA_AUDIO};
        if (Build.VERSION.SDK_INT >= 29) return new String[]{Manifest.permission.READ_EXTERNAL_STORAGE};
        return new String[]{Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE};
    }

    private static String key(File f) { return f.getName() + "|" + f.length(); }

    /** Songs in the folder and the inbox, oldest first (the order they're sent in). */
    List<File> files() {
        List<File> out = new ArrayList<>();
        try { folder().mkdirs(); } catch (Exception ignored) {}
        for (File dir : new File[]{folder(), inbox()}) {
            File[] list = null;
            try { list = dir.listFiles(); } catch (Exception ignored) {}
            if (list == null) continue;
            for (File f : list) {
                if (f.isFile() && !f.getName().startsWith(".") && isAudio(f.getName()) && !sent.contains(key(f))) out.add(f);
            }
        }
        out.sort((a, b) -> Long.compare(a.lastModified(), b.lastModified()));
        return out;
    }

    /** For the page: where the folder is, whether Musiplex may read it, and each song's status. */
    String json() {
        JSONObject o = new JSONObject();
        try {
            JSONArray items = new JSONArray();
            for (File f : files()) {
                String s = status.get(f.getPath());
                items.put(new JSONObject().put("name", f.getName()).put("size", f.length())
                        .put("status", s == null ? "waiting" : s.startsWith("sending") ? "sending" : s)
                        .put("progress", s != null && s.startsWith("sending:") ? Double.parseDouble(s.substring(8)) : 0));
            }
            o.put("path", "Music › Floaters").put("allowed", allowed()).put("wifi", onWifi()).put("items", items);
        } catch (Exception ignored) {
        }
        return o.toString();
    }

    /** The server to send to (null when not connected); sends whatever is waiting. */
    void send(String url) {
        uploadURL = url;
        pump();
    }

    void retry() {
        status.values().removeIf("failed"::equals);
        pump();
    }

    void pump() {
        if (busy) return;
        busy = true;
        one.execute(() -> {
            try {
                while (uploadURL != null && onWifi()) {
                    File next = null;
                    for (File f : files()) {
                        if (!"failed".equals(status.get(f.getPath()))) { next = f; break; }
                    }
                    if (next == null) break;
                    upload(next, uploadURL);      // tells the page as it goes
                }
            } finally {
                busy = false;
            }
        });
    }

    void changed(boolean kept) {
        app.js("window.onFloaters && window.onFloaters(" + kept + ")");
    }

    /** Wi-Fi or a cable, not metered: songs never go up over mobile data. */
    private boolean onWifi() {
        try {
            ConnectivityManager cm = (ConnectivityManager) app.getSystemService(Context.CONNECTIVITY_SERVICE);
            NetworkCapabilities c = cm.getNetworkCapabilities(cm.getActiveNetwork());
            return c != null && (c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
                    && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
        } catch (Exception e) {
            return false;
        }
    }

    private void upload(File f, String url) {
        String path = f.getPath();
        status.put(path, "sending:0");
        changed(false);
        HttpURLConnection c = null;
        try {
            String name = URLEncoder.encode(f.getName(), "UTF-8").replace("+", "%20");
            c = (HttpURLConnection) new URL(url + "&name=" + name).openConnection();
            c.setRequestMethod("POST");
            c.setDoOutput(true);
            c.setConnectTimeout(8000);
            c.setReadTimeout(60000);
            c.setFixedLengthStreamingMode(f.length());
            c.setRequestProperty("Content-Type", "application/octet-stream");
            long total = Math.max(1, f.length()), done = 0, shown = 0;
            try (InputStream in = new FileInputStream(f); OutputStream out = c.getOutputStream()) {
                byte[] buf = new byte[131072];
                int n;
                while ((n = in.read(buf)) > 0) {
                    out.write(buf, 0, n);
                    done += n;
                    if (done - shown > total / 20) {
                        shown = done;
                        status.put(path, "sending:" + ((double) done / total));
                        changed(false);
                    }
                }
            }
            if (c.getResponseCode() != 200) throw new Exception("server said " + c.getResponseCode());
            byte[] body = MainActivity.drain(c.getInputStream());
            String id = new JSONObject(new String(body, "UTF-8")).getString("id");
            status.remove(path);
            keep(f, id);
            changed(true);
        } catch (Exception e) {
            status.put(path, "failed");
            changed(false);
        } finally {
            if (c != null) c.disconnect();
        }
    }

    /** Moves a sent song into this phone's downloads (as its library ID), so it plays offline. */
    private void keep(File f, String id) {
        String name = f.getName();
        String ext = name.substring(name.lastIndexOf('.') + 1).replaceAll("[^a-zA-Z0-9]", "");
        File songs = new File(app.getFilesDir(), "songs");
        songs.mkdirs();
        File target = new File(songs, id + "." + ext);
        if (f.renameTo(target)) return;
        boolean copied = false;
        try (InputStream in = new FileInputStream(f); OutputStream out = new FileOutputStream(target)) {
            byte[] buf = new byte[131072];
            int n;
            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
            copied = true;
        } catch (Exception ignored) {
        }
        if (copied && f.delete()) return;
        // Another app owns the file (Android won't let Musiplex remove it): leave it where it
        // is, remember it's been sent, and don't keep a second copy.
        if (copied) target.delete();
        sent.edit().putString(key(f), id).apply();
    }
}
