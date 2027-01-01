package com.musiplex.android;

import android.Manifest;
import android.annotation.SuppressLint;
import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioManager;
import android.net.ConnectivityManager;
import android.net.NetworkCapabilities;
import android.graphics.Color;
import android.net.Uri;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
import android.net.wifi.WifiManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.OpenableColumns;
import android.database.Cursor;
import android.widget.Toast;
import android.provider.Settings;
import android.util.Base64;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.InetAddress;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Musiplex for Android. The player is the shared Musiplex page (Client/musiplex.html, bundled
 * as assets/index.html), the same one the Windows and Linux app windows use. This class hosts
 * it and adds what a page can't do: finding servers on the Wi-Fi, downloads for offline, the
 * lock-screen player and widgets (PlaybackService, Widgets), and shortcuts.
 *
 * Nothing about anyone is built in: the server address, its key and this phone's ID are made
 * or entered here and kept only on this phone.
 */
public class MainActivity extends Activity {
    static MainActivity current;
    private WebView web;
    private boolean ready = false;
    private final List<String> waiting = new ArrayList<>();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newFixedThreadPool(4);
    private NsdManager nsd;
    private NsdManager.DiscoveryListener discovery;
    private WifiManager.MulticastLock multicast;
    private Floaters floaters;

    /** A button outside the app (lock screen, notification, widget, shortcut) was pressed. */
    static void remote(Context ctx, String action, String value) {
        String call = "window.remote && window.remote(" + JSONObject.quote(action) + "," + (value == null ? "null" : JSONObject.quote(value)) + ")";
        if (current != null) {
            current.js(call);
        } else {
            Intent i = new Intent(ctx, PlayerActivity.class).putExtra("action", action).putExtra("value", value).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            try { ctx.startActivity(i); } catch (Exception ignored) {}
        }
    }

    @SuppressLint({"SetJavaScriptEnabled", "AddJavascriptInterface"})
    private static final int CHOOSE_FILE = 42;
    private android.webkit.ValueCallback<Uri[]> choosing;

    @Override
    protected void onActivityResult(int code, int result, Intent data) {
        if (code == CHOOSE_FILE) {
            if (choosing != null) choosing.onReceiveValue(WebChromeClient.FileChooserParams.parseResult(result, data));
            choosing = null;
            return;
        }
        super.onActivityResult(code, result, data);
    }

    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        current = this;
        floaters = new Floaters(this);
        android.content.SharedPreferences was = getSharedPreferences("look", MODE_PRIVATE);
        bars(was.getInt("bg", Color.parseColor("#16202b")), was.getBoolean("light", false));
        web = new WebView(this);
        web.setBackgroundColor(was.getInt("bg", Color.parseColor("#16202b")));
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setMediaPlaybackRequiresUserGesture(false);
        s.setMixedContentMode(WebSettings.MIXED_CONTENT_ALWAYS_ALLOW);
        s.setAllowFileAccess(true);   // downloaded songs play from the app's own storage
        // The Sound tab (equalizer, boost, balance) processes the music with Web Audio, which
        // needs the page to be allowed to read the downloaded files it plays.
        s.setAllowFileAccessFromFileURLs(true);
        web.setWebViewClient(new WebViewClient() {
            /** The page can use the phone (its bridge), so nothing but Musiplex's own page opens in here (4.2). */
            @Override
            public boolean shouldOverrideUrlLoading(WebView view, android.webkit.WebResourceRequest to) {
                String url = to.getUrl().toString();
                if (url.startsWith("file:///android_asset/")) return false;
                if (to.isForMainFrame() && to.hasGesture() && url.startsWith("https://")) {
                    try { startActivity(new Intent(Intent.ACTION_VIEW, to.getUrl())); } catch (Exception ignored) {}
                }
                return true;
            }

            @Override
            public void onPageFinished(WebView view, String url) {
                ready = true;
                for (String c : waiting) web.evaluateJavascript(c, null);
                waiting.clear();
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            /** Choosing a cover or a friend's taste file (4.2: these buttons did nothing on Android). */
            @Override
            public boolean onShowFileChooser(WebView view, android.webkit.ValueCallback<Uri[]> done, FileChooserParams what) {
                if (choosing != null) choosing.onReceiveValue(null);
                choosing = done;
                try {
                    startActivityForResult(what.createIntent(), CHOOSE_FILE);
                    return true;
                } catch (Exception e) {
                    choosing = null;
                    return false;
                }
            }
        });
        web.addJavascriptInterface(new Bridge(), "Android");
        setContentView(web);
        web.loadUrl("file:///android_asset/index.html");
        handle(getIntent());
        ((AudioManager) getSystemService(Context.AUDIO_SERVICE)).registerAudioDeviceCallback(speakers, main);

        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, 1);
        }
    }

    /** The phone's own bars take the look's color; on a bright one their symbols are dark. */
    private void bars(int bg, boolean light) {
        getWindow().setStatusBarColor(bg);
        getWindow().setNavigationBarColor(bg);
        android.view.View v = getWindow().getDecorView();
        int dark = android.view.View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | android.view.View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
        v.setSystemUiVisibility(light ? v.getSystemUiVisibility() | dark : v.getSystemUiVisibility() & ~dark);
    }

    /** The phone went dark or bright: the Daylight look follows. */
    @Override
    public void onConfigurationChanged(android.content.res.Configuration c) {
        super.onConfigurationChanged(c);
        js("window.onDay && window.onDay()");
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        handle(intent);
    }

    @Override
    protected void onResume() {
        super.onResume();
        if (floaters != null) floaters.pump();      // songs added to Music › Floaters meanwhile
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] perms, int[] results) {
        super.onRequestPermissionsResult(code, perms, results);
        if (code == 7) { floaters.changed(false); floaters.pump(); }
    }

    /** Songs shared to Musiplex from another app go to Floaters. */
    private boolean shared(Intent intent) {
        String a = intent == null ? null : intent.getAction();
        if (!Intent.ACTION_SEND.equals(a) && !Intent.ACTION_SEND_MULTIPLE.equals(a)) return false;
        List<Uri> uris = new ArrayList<>();
        if (Intent.ACTION_SEND.equals(a)) {
            Uri u = intent.getParcelableExtra(Intent.EXTRA_STREAM);
            if (u != null) uris.add(u);
        } else {
            ArrayList<Uri> list = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
            if (list != null) uris.addAll(list);
        }
        intent.setAction(null);
        if (uris.isEmpty()) return true;
        io.execute(() -> {
            int n = 0;
            for (Uri u : uris) {
                String name = null;
                try (Cursor c = getContentResolver().query(u, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
                    if (c != null && c.moveToFirst()) name = c.getString(0);
                } catch (Exception ignored) {}
                if (name == null) name = u.getLastPathSegment();
                if (name == null) continue;
                name = new File(name).getName().replaceAll("[\\\\/:*?\"<>|]", " ").trim();
                if (!Floaters.isAudio(name)) {
                    String type = getContentResolver().getType(u);
                    String ext = type == null ? null : android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(type);
                    if (ext == null || !Floaters.isAudio("x." + ext)) continue;
                    name = name + "." + ext;
                }
                File target = new File(floaters.inbox(), name);
                for (int i = 1; target.exists(); i++) {
                    int dot = name.lastIndexOf('.');
                    target = new File(floaters.inbox(), name.substring(0, dot) + " (" + i + ")" + name.substring(dot));
                }
                try (InputStream in = getContentResolver().openInputStream(u); FileOutputStream out = new FileOutputStream(target)) {
                    if (in == null) continue;
                    byte[] buf = new byte[131072];
                    int r;
                    while ((r = in.read(buf)) > 0) out.write(buf, 0, r);
                    n++;
                } catch (Exception e) {
                    target.delete();
                }
            }
            final int added = n;
            main.post(() -> Toast.makeText(this, added == 0 ? "That isn't a song Musiplex can play"
                    : added + (added == 1 ? " song" : " songs") + " added to Floaters", Toast.LENGTH_SHORT).show());
            floaters.changed(false);
            floaters.pump();
        });
        return true;
    }

    private static String quoted(String s) { return s == null ? "null" : JSONObject.quote(s); }

    /** Widgets and long-press shortcuts open the app with an action (surprise, continue, …). */
    private void handle(Intent intent) {
        if (shared(intent)) return;
        Uri back = intent == null ? null : intent.getData();
        if (back != null && "musiplex".equals(back.getScheme()) && "signin".equals(back.getHost())) {
            // Musiplex Online: the browser is done with Google. The code only works with the
            // secret the page kept, so a link from anywhere else does nothing.
            js("window.googleBack && window.googleBack(" + quoted(back.getQueryParameter("code")) + "," + quoted(back.getQueryParameter("error"))
                    + "," + (back.getQueryParameter("linked") != null) + ")");
            intent.setData(null);
            return;
        }
        if (intent != null && android.provider.MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH.equals(intent.getAction())) {
            // Google Assistant: "play … on Musiplex" (4.3). Nothing named means just play.
            String q = intent.getStringExtra(android.app.SearchManager.QUERY);
            js("window.remote && window.remote(\"search\"," + JSONObject.quote(q == null ? "" : q) + ")");
            intent.setAction(null);
            return;
        }
        String action = intent == null ? null : intent.getStringExtra("action");
        if (action != null && !action.equals("open")) {
            String value = intent.getStringExtra("value");
            js("window.remote && window.remote(" + JSONObject.quote(action) + "," + (value == null ? "null" : JSONObject.quote(value)) + ")");
            intent.removeExtra("action");
        }
    }

    @Override
    public void onBackPressed() {
        web.evaluateJavascript("window.goBack && window.goBack()", value -> {
            if (!"true".equals(value)) moveTaskToBack(true);  // keep playing in the background
        });
    }

    /** Headphones, earbuds or a speaker connected or disconnected: the page pauses. */
    private final AudioDeviceCallback speakers = new AudioDeviceCallback() {
        private boolean primed;     // the first call just lists what's already connected

        @Override
        public void onAudioDevicesAdded(AudioDeviceInfo[] added) {
            if (!primed) { primed = true; return; }
            changed(added);
        }

        @Override
        public void onAudioDevicesRemoved(AudioDeviceInfo[] removed) { changed(removed); }

        private void changed(AudioDeviceInfo[] devices) {
            for (AudioDeviceInfo d : devices) {
                if (d.isSink() && d.getType() != AudioDeviceInfo.TYPE_TELEPHONY) {
                    if (ready) web.evaluateJavascript("window.speakerChanged && window.speakerChanged()", null);
                    return;
                }
            }
        }
    };

    @Override
    protected void onDestroy() {
        ((AudioManager) getSystemService(Context.AUDIO_SERVICE)).unregisterAudioDeviceCallback(speakers);
        stopDiscovery();
        current = null;
        PlaybackService.update(this, new JSONObject());
        web.destroy();
        io.shutdownNow();
        super.onDestroy();
    }

    void js(String code) {
        main.post(() -> {
            if (ready) web.evaluateJavascript(code, null); else waiting.add(code);
        });
    }

    // ---- finding servers on the Wi-Fi (Bonjour / mDNS: _musiplex._tcp)

    private void startDiscovery() {
        stopDiscovery();
        nsd = (NsdManager) getSystemService(Context.NSD_SERVICE);
        WifiManager wifi = (WifiManager) getApplicationContext().getSystemService(Context.WIFI_SERVICE);
        if (wifi != null) {
            multicast = wifi.createMulticastLock("musiplex");
            multicast.setReferenceCounted(false);
            multicast.acquire();
        }
        discovery = new NsdManager.DiscoveryListener() {
            @Override public void onDiscoveryStarted(String type) {}
            @Override public void onDiscoveryStopped(String type) {}
            @Override public void onStartDiscoveryFailed(String type, int code) {}
            @Override public void onStopDiscoveryFailed(String type, int code) {}
            @Override public void onServiceLost(NsdServiceInfo info) {}
            @Override public void onServiceFound(NsdServiceInfo info) {
                nsd.resolveService(info, new NsdManager.ResolveListener() {
                    @Override public void onResolveFailed(NsdServiceInfo i, int code) {}
                    @Override public void onServiceResolved(NsdServiceInfo i) {
                        String host = null;
                        Map<String, byte[]> attrs = i.getAttributes();
                        if (attrs != null && attrs.get("ip") != null) host = new String(attrs.get("ip"), StandardCharsets.UTF_8);
                        InetAddress addr = i.getHost();
                        if ((host == null || host.isEmpty()) && addr != null) host = addr.getHostAddress();
                        if (host == null || host.contains(":")) return;
                        js("window.onFound && window.onFound(" + JSONObject.quote(i.getServiceName()) + "," + JSONObject.quote(host) + ")");
                    }
                });
            }
        };
        try {
            nsd.discoverServices("_musiplex._tcp", NsdManager.PROTOCOL_DNS_SD, discovery);
        } catch (Exception ignored) {
        }
    }

    private void stopDiscovery() {
        if (nsd != null && discovery != null) {
            try { nsd.stopServiceDiscovery(discovery); } catch (Exception ignored) {}
        }
        discovery = null;
        if (multicast != null && multicast.isHeld()) multicast.release();
    }

    void updateState(JSONObject state) {
        js("window.onUpdate && window.onUpdate(" + JSONObject.quote(state.toString()) + ")");
    }

    static byte[] drain(InputStream in) throws Exception {
        try (InputStream i = in) {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            byte[] buf = new byte[65536];
            int n;
            while ((n = i.read(buf)) > 0) out.write(buf, 0, n);
            return out.toByteArray();
        }
    }

    private static byte[] read(String url, int timeout) throws Exception {
        return read(url, 5000, timeout);
    }

    static byte[] read(String url, int connect, int timeout) throws Exception {
        HttpURLConnection c = Safe.connect(url);
        c.setConnectTimeout(connect);
        c.setReadTimeout(timeout);
        try {
            if (c.getResponseCode() != 200) return null;
            try (InputStream in = c.getInputStream()) {
                ByteArrayOutputStream out = new ByteArrayOutputStream();
                byte[] buf = new byte[65536];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                return out.toByteArray();
            }
        } finally {
            c.disconnect();
        }
    }

    // ---- what the page can call

    private class Bridge {
        /** Whether the phone is in its bright mode (the page can't tell by itself in here). */
        @JavascriptInterface
        public boolean isDay() {
            return (getResources().getConfiguration().uiMode & android.content.res.Configuration.UI_MODE_NIGHT_MASK) != android.content.res.Configuration.UI_MODE_NIGHT_YES;
        }

        /** The look that was picked (4.3): its page color and accent, whether it's a bright one, and the logo. */
        @JavascriptInterface
        public void look(String bg, String accent, boolean light, String logo) {
            main.post(() -> {
                try {
                    int b = Color.parseColor(bg.length() == 4 ? "#" + bg.charAt(1) + bg.charAt(1) + bg.charAt(2) + bg.charAt(2) + bg.charAt(3) + bg.charAt(3) : bg);
                    getSharedPreferences("look", MODE_PRIVATE).edit().putInt("bg", b).putInt("accent", Color.parseColor(accent)).putBoolean("light", light).putString("logo", logo).apply();
                    bars(b, light);
                    web.setBackgroundColor(b);
                } catch (Exception ignored) {}
            });
        }

        /** Plain GET (the song list), answered with window.onFetched(id, status, text). */
        @JavascriptInterface
        public void get(final String id, final String url) {
            io.execute(() -> {
                byte[] b = null;
                try { b = read(url, 30000); } catch (Exception ignored) {}
                js("window.onFetched(" + JSONObject.quote(id) + "," + (b == null ? 0 : 200) + "," + JSONObject.quote(b == null ? "" : new String(b, StandardCharsets.UTF_8)) + ")");
            });
        }

        /** Artwork as a data: URL (so the page can read its colours). */
        @JavascriptInterface
        public void getDataURL(final String id, final String url) {
            io.execute(() -> {
                byte[] b = null;
                try { b = read(url, 15000); } catch (Exception ignored) {}
                String out = b == null ? "" : "data:image/jpeg;base64," + Base64.encodeToString(b, Base64.NO_WRAP);
                js("window.onFetched(" + JSONObject.quote(id) + "," + (b == null ? 0 : 200) + "," + JSONObject.quote(out) + ")");
            });
        }

        /** The app's version, for Settings. */
        /** Sign-in keys for Musiplex Online, encrypted (4.4.1). */
        @JavascriptInterface
        public String keys() { return Safe.read(MainActivity.this); }

        @JavascriptInterface
        public boolean keepKeys(String json) { return Safe.keep(MainActivity.this, json); }

        @JavascriptInterface
        public String appVersion() {
            try {
                android.content.pm.PackageInfo info = getPackageManager().getPackageInfo(getPackageName(), 0);
                return info.versionName + " (" + info.versionCode + ")";
            } catch (Exception e) { return "4.3"; }
        }

        @JavascriptInterface
        public void discover(boolean on) {
            main.post(() -> { if (on) startDiscovery(); else stopDiscovery(); });
        }

        /** The phone's media volume (0…1) and whether it's going to headphones or earbuds,
         *  for the ear under the volume bar. */
        @JavascriptInterface
        public String soundOutput() {
            JSONObject o = new JSONObject();
            try {
                AudioManager am = (AudioManager) getSystemService(Context.AUDIO_SERVICE);
                int max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
                double v = max > 0 ? (double) am.getStreamVolume(AudioManager.STREAM_MUSIC) / max : 1;
                boolean phones = false;
                for (AudioDeviceInfo d : am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
                    int t = d.getType();
                    String name = d.getProductName() == null ? "" : d.getProductName().toString().toLowerCase();
                    boolean speakerName = name.contains("speaker") || name.contains("soundbar") || name.contains("boom")
                            || name.contains("car") || name.contains("tv");
                    if (t == AudioDeviceInfo.TYPE_WIRED_HEADPHONES || t == AudioDeviceInfo.TYPE_WIRED_HEADSET
                            || t == AudioDeviceInfo.TYPE_USB_HEADSET
                            || ((t == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP || t == 26 /* TYPE_BLE_HEADSET */) && !speakerName)) {
                        phones = true;
                    }
                }
                o.put("v", v).put("phones", phones).put("builtin", !phones);
            } catch (Exception e) {
                return "null";
            }
            return o.toString();
        }

        /** On Wi-Fi or a cable, and not a metered network (lyrics only load then, never on mobile data). */
        @JavascriptInterface
        public boolean onWifi() {
            try {
                ConnectivityManager cm = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
                NetworkCapabilities c = cm.getNetworkCapabilities(cm.getActiveNetwork());
                return c != null && (c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
                        && c.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED);
            } catch (Exception e) {
                return false;
            }
        }

        /** Shown as this phone's name on your other devices. */
        @JavascriptInterface
        public String deviceName() {
            String n = null;
            try { n = Settings.Global.getString(getContentResolver(), "device_name"); } catch (Exception ignored) {}
            if (n == null || n.isEmpty()) n = Build.MODEL;
            return n;
        }

        /** What's playing (here or on another device): lock screen, notification, widgets. */
        @JavascriptInterface
        public void nowPlaying(String json) {
            main.post(() -> {
                try { PlaybackService.update(MainActivity.this, new JSONObject(json)); } catch (Exception ignored) {}
            });
        }

        /** Host Your Own Server: copy a command, or send it to another device (Messages, email…). */
        @JavascriptInterface
        public void copy(String text) {
            main.post(() -> {
                ClipboardManager cm = (ClipboardManager) getSystemService(Context.CLIPBOARD_SERVICE);
                if (cm != null) cm.setPrimaryClip(ClipData.newPlainText("Musiplex", text));
            });
        }

        @JavascriptInterface
        public void share(String text) {
            main.post(() -> {
                Intent i = new Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text);
                try { startActivity(Intent.createChooser(i, "Send to")); } catch (Exception ignored) {}
            });
        }

        @JavascriptInterface
        public void openUrl(String url) {
            main.post(() -> {
                if (url == null || !url.matches("(?i)(https?://|otpauth://totp/).*")) return;      // web pages, and an authenticator app
                try { startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url))); } catch (Exception ignored) {}
            });
        }

        @JavascriptInterface
        public void openBrowser(String home) {
            main.post(() -> startActivity(new Intent(MainActivity.this, BrowserActivity.class).putExtra("home", home)));
        }

        // ---- updates from GitHub

        @JavascriptInterface
        public void checkUpdate() {
            io.execute(() -> Updater.check(getApplicationContext(), MainActivity.this::updateState));
        }

        @JavascriptInterface
        public void installUpdate() {
            io.execute(() -> Updater.install(getApplicationContext(), MainActivity.this::updateState));
        }

        @JavascriptInterface
        public void openInstallSettings() {
            open(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + getPackageName())));
        }

        // ---- Focus mode (FocusGuard does the blocking)

        /** Whether Focus is on and which apps are on the list, for when Musiplex isn't open. */
        @JavascriptInterface
        public void setFocus(String json) {
            FocusGuard.save(getApplicationContext(), json);
        }

        @JavascriptInterface
        public boolean focusAllowed() {
            return FocusGuard.allowed(MainActivity.this);
        }

        @JavascriptInterface
        public void openFocusSettings() {
            open(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS));
        }

        @JavascriptInterface
        public void openAppInfo() {
            open(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + getPackageName())));
        }

        /** Apps that can go on the list (not the home screen, Settings or Musiplex itself),
         *  answered with window.onFocusApps(json). */
        @JavascriptInterface
        public void focusApps() {
            io.execute(() -> {
                PackageManager pm = getPackageManager();
                Set<String> skip = new HashSet<>();
                skip.add(getPackageName());
                skip.add("com.android.systemui");
                for (Intent i : new Intent[]{new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME), new Intent(Settings.ACTION_SETTINGS), new Intent(Intent.ACTION_DIAL)}) {
                    ResolveInfo r = pm.resolveActivity(i, PackageManager.MATCH_DEFAULT_ONLY);
                    if (r != null && r.activityInfo != null) skip.add(r.activityInfo.packageName);
                }
                TreeMap<String, JSONObject> apps = new TreeMap<>(String.CASE_INSENSITIVE_ORDER);
                for (ResolveInfo r : pm.queryIntentActivities(new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)) {
                    String id = r.activityInfo.packageName;
                    if (!skip.add(id)) continue;          // each app once
                    String name = String.valueOf(r.loadLabel(pm));
                    try { apps.put(name + "|" + id, new JSONObject().put("id", id).put("name", name)); } catch (Exception ignored) {}
                }
                js("window.onFocusApps && window.onFocusApps(" + JSONObject.quote(new JSONArray(apps.values()).toString()) + ")");
            });
        }

        private void open(Intent i) {
            main.post(() -> {
                try { startActivity(i); } catch (Exception ignored) {}
            });
        }

        // ---- Floaters (Music › Floaters and songs shared to Musiplex → the server's Floaters)

        @JavascriptInterface
        public String floaters() { return floaters.json(); }

        /** The server's upload address while connected (null when not): sends what's waiting. */
        @JavascriptInterface
        public void sendFloaters(String url) { floaters.send(url == null || url.isEmpty() ? null : url); }

        @JavascriptInterface
        public void retryFloaters() { floaters.retry(); }

        @JavascriptInterface
        public void allowFloaters() {
            main.post(() -> requestPermissions(floaters.permissions(), 7));
        }

        // ---- downloads (songs kept on this phone, for offline)

        private File songs() {
            File d = new File(getFilesDir(), "songs");
            d.mkdirs();
            return d;
        }

        /** Downloads one song; progress via window.onDownload(id, fraction), -1 on failure. */
        @JavascriptInterface
        public void download(final String id, final String ext, final String url) {
            io.execute(() -> {
                File part = new File(songs(), id + ".part");
                File done = new File(songs(), id + "." + ext.replaceAll("[^a-zA-Z0-9]", ""));
                try {
                    HttpURLConnection c = Safe.connect(url);
                    c.setConnectTimeout(8000);
                    c.setReadTimeout(30000);
                    long total = c.getContentLengthLong();
                    long got = 0, shown = 0;
                    try (InputStream in = c.getInputStream(); FileOutputStream out = new FileOutputStream(part)) {
                        byte[] buf = new byte[131072];
                        int n;
                        while ((n = in.read(buf)) > 0) {
                            out.write(buf, 0, n);
                            got += n;
                            if (total > 0 && got - shown > total / 20) {
                                shown = got;
                                js("window.onDownload && window.onDownload(" + JSONObject.quote(id) + "," + ((double) got / total) + ")");
                            }
                        }
                    }
                    c.disconnect();
                    if (!part.renameTo(done)) throw new Exception("rename");
                    js("window.onDownload && window.onDownload(" + JSONObject.quote(id) + ",1)");
                } catch (Exception e) {
                    part.delete();
                    js("window.onDownload && window.onDownload(" + JSONObject.quote(id) + ",-1)");
                }
            });
        }

        /** Downloaded songs: [{id, url, size}] (url plays straight from this phone). */
        @JavascriptInterface
        public String downloads() {
            JSONArray out = new JSONArray();
            File[] files = songs().listFiles();
            if (files != null) for (File f : files) {
                String name = f.getName();
                int dot = name.lastIndexOf('.');
                if (dot <= 0 || name.endsWith(".part")) continue;
                try {
                    out.put(new JSONObject().put("id", name.substring(0, dot)).put("url", "file://" + f.getAbsolutePath()).put("size", f.length()));
                } catch (Exception ignored) {
                }
            }
            return out.toString();
        }

        @JavascriptInterface
        public void removeDownload(String id) {
            File[] files = songs().listFiles();
            if (files != null) for (File f : files) if (f.getName().startsWith(id + ".")) f.delete();
        }
    }
}
