package com.musiplex.android;

import android.accessibilityservice.AccessibilityService;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.view.accessibility.AccessibilityEvent;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Focus mode on this phone: opening an app on the Focus list while Focus is on goes back to
 * Musiplex. Android tells this service only which app came to the front; it can't read the
 * screen or what's typed (see res/xml/focus_guard.xml), and it keeps none of it.
 *
 * The list, and whether Focus is on, come from the Focus page (save). If Focus was turned on
 * somewhere else while Musiplex was closed here, opening a listed app asks the server first.
 */
public class FocusGuard extends AccessibilityService {
    private static final String PREFS = "focus";
    private static FocusGuard running;
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private volatile long asked = 0;
    private volatile String front = "";

    /** The Focus page's copy, kept so the guard works when Musiplex isn't open. */
    static void save(Context ctx, String json) {
        try {
            JSONObject n = new JSONObject(json);
            SharedPreferences p = prefs(ctx);
            JSONObject old = new JSONObject(p.getString("state", "{}"));
            if (n.optDouble("changed", 0) < old.optDouble("changed", 0)) {   // the server told the guard something newer
                n.put("on", old.optBoolean("on")).put("changed", old.optDouble("changed", 0)).put("from", old.optString("from"));
            }
            p.edit().putString("state", n.toString()).apply();
        } catch (Exception ignored) {
        }
        FocusGuard g = running;
        if (g != null) g.check(g.front);     // turned on while a listed app is in front
    }

    /** While Focus is on, Musiplex's own browser doesn't open its websites either. */
    static boolean blocksSite(Context ctx, String host) {
        if (host == null || host.isEmpty()) return false;
        try {
            JSONObject s = new JSONObject(prefs(ctx).getString("state", "{}"));
            if (!s.optBoolean("on")) return false;
            JSONArray domains = s.optJSONArray("domains");
            String h = host.toLowerCase();
            for (int i = 0; domains != null && i < domains.length(); i++) {
                String d = domains.optString(i).toLowerCase();
                if (!d.isEmpty() && (h.equals(d) || h.endsWith("." + d))) return true;
            }
        } catch (Exception ignored) {
        }
        return false;
    }

    static boolean allowed(Context ctx) {
        String on = Settings.Secure.getString(ctx.getContentResolver(), Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES);
        if (on == null) return false;
        ComponentName me = new ComponentName(ctx, FocusGuard.class);
        for (String s : on.split(":")) if (me.equals(ComponentName.unflattenFromString(s))) return true;
        return false;
    }

    private static SharedPreferences prefs(Context ctx) {
        return ctx.getSharedPreferences(PREFS, MODE_PRIVATE);
    }

    private JSONObject state() {
        try {
            return new JSONObject(prefs(this).getString("state", "{}"));
        } catch (Exception e) {
            return new JSONObject();
        }
    }

    @Override
    protected void onServiceConnected() {
        running = this;
    }

    @Override
    public void onDestroy() {
        running = null;
        io.shutdownNow();
        super.onDestroy();
    }

    @Override
    public void onInterrupt() {
    }

    @Override
    public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event.getEventType() != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED || event.getPackageName() == null) return;
        front = event.getPackageName().toString();
        check(front);
    }

    private static boolean listed(JSONObject state, String pkg) {
        JSONArray apps = state.optJSONArray("apps");
        for (int i = 0; apps != null && i < apps.length(); i++) if (pkg.equals(apps.optString(i))) return true;
        return false;
    }

    private void check(String pkg) {
        if (pkg.isEmpty() || pkg.equals(getPackageName())) return;
        JSONObject s = state();
        if (!listed(s, pkg)) return;
        if (s.optBoolean("on")) block(pkg);
        long now = System.currentTimeMillis();
        if (now - asked < 10000) return;
        asked = now;
        io.execute(() -> ask(pkg));
    }

    /** Ask the server whether Focus is on now: it may have changed while Musiplex was closed. */
    private void ask(String pkg) {
        JSONObject s = state();
        String token = s.optString("token");
        JSONArray hosts = s.optJSONArray("hosts");
        if (token.isEmpty() || hosts == null) return;
        Set<String> tried = new HashSet<>();
        for (int i = 0; i < hosts.length() && i < 4; i++) {
            String host = hosts.optString(i);
            if (host.isEmpty() || !tried.add(host)) continue;
            byte[] b;
            try {
                b = MainActivity.read("http://" + host + ":" + s.optInt("port", 7860) + "/focus?t=" + java.net.URLEncoder.encode(token, "UTF-8"), 2500, 2500);
                if (b == null) continue;
                JSONObject r = new JSONObject(new String(b, java.nio.charset.StandardCharsets.UTF_8));
                boolean was = s.optBoolean("on");
                if (r.optDouble("changed", 0) <= s.optDouble("changed", 0)) return;
                boolean on = r.optBoolean("on");
                // Read it again: the Focus page may have saved something in the meantime.
                s = state();
                s.put("on", on).put("changed", r.optDouble("changed", 0)).put("from", r.optString("ownerName"));
                prefs(this).edit().putString("state", s.toString()).apply();
                if (on && !was && pkg.equals(front)) main.post(() -> block(pkg));
                return;
            } catch (Exception ignored) {
            }
        }
    }

    private void block(String pkg) {
        String name = pkg;
        try {
            name = getPackageManager().getApplicationLabel(getPackageManager().getApplicationInfo(pkg, 0)).toString();
        } catch (Exception ignored) {
        }
        performGlobalAction(GLOBAL_ACTION_HOME);
        try {
            startActivity(new Intent(this, PlayerActivity.class).putExtra("action", "focus").putExtra("value", name)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT));
        } catch (Exception ignored) {
        }
    }
}
