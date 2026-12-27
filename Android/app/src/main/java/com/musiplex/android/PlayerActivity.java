package com.musiplex.android;

/**
 * Musiplex's screen, under a name of its own (4.3). The icon on the home screen is one of three aliases in the
 * manifest, one per logo; the first is called MainActivity, like the screen was before, so icons already on home
 * screens stay where they are. Code opens this one, because an alias can be off.
 */
public class PlayerActivity extends MainActivity {
    private static final String[] LOGOS = {"record", "bars", "pulse"}, ALIASES = {".MainActivity", ".LogoBars", ".LogoPulse"};

    /** The icon changes when you leave the app: some phones close an app whose icon changes while it's open. */
    @Override
    protected void onStop() {
        super.onStop();
        if (!PlaybackService.quiet()) return;
        String want = getSharedPreferences("look", MODE_PRIVATE).getString("logo", "record");
        android.content.pm.PackageManager pm = getPackageManager();
        for (int pass = 0; pass < 2; pass++) {              // the new one on first, then the others off
            for (int i = 0; i < LOGOS.length; i++) {
                boolean on = LOGOS[i].equals(want);
                if (on != (pass == 0)) continue;
                android.content.ComponentName c = new android.content.ComponentName(this, "com.musiplex.android" + ALIASES[i]);
                int state = on == (i == 0) ? android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DEFAULT
                        : on ? android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED : android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED;
                try {
                    if (pm.getComponentEnabledSetting(c) != state) pm.setComponentEnabledSetting(c, state, android.content.pm.PackageManager.DONT_KILL_APP);
                } catch (Exception ignored) {}
            }
        }
    }
}
