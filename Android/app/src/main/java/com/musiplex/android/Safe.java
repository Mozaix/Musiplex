package com.musiplex.android;

import android.content.Context;
import android.net.Uri;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.Base64;

import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.security.KeyStore;

import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Sign-in keys (4.4.1): kept encrypted with a key that never leaves the phone's own key store, and sent in a
 *  header instead of in the address, where a log or a history could keep them. */
final class Safe {
    private static final String NAME = "musiplex-online";

    private static SecretKey key() throws Exception {
        KeyStore store = KeyStore.getInstance("AndroidKeyStore");
        store.load(null);
        if (store.getKey(NAME, null) instanceof SecretKey) return (SecretKey) store.getKey(NAME, null);
        KeyGenerator g = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore");
        g.init(new KeyGenParameterSpec.Builder(NAME, KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build());
        return g.generateKey();
    }

    /** True: they're kept, and can be read back. (If not, the page keeps them as it did before.) */
    static synchronized boolean keep(Context c, String text) {
        try {
            Cipher x = Cipher.getInstance("AES/GCM/NoPadding");
            x.init(Cipher.ENCRYPT_MODE, key());
            byte[] iv = x.getIV(), body = x.doFinal(text.getBytes(StandardCharsets.UTF_8));
            String kept = Base64.encodeToString(iv, Base64.NO_WRAP) + "." + Base64.encodeToString(body, Base64.NO_WRAP);
            return text.equals(open(kept)) && c.getSharedPreferences("safe", Context.MODE_PRIVATE).edit().putString("keys", kept).commit();
        } catch (Exception e) {
            return false;
        }
    }

    static synchronized String read(Context c) {
        try {
            String kept = c.getSharedPreferences("safe", Context.MODE_PRIVATE).getString("keys", "");
            return kept.isEmpty() ? "{}" : open(kept);
        } catch (Exception e) {
            return "{}";                 // the phone's key store was reset: sign in again
        }
    }

    private static String open(String kept) throws Exception {
        String[] part = kept.split("\\.");
        Cipher x = Cipher.getInstance("AES/GCM/NoPadding");
        x.init(Cipher.DECRYPT_MODE, key(), new GCMParameterSpec(128, Base64.decode(part[0], Base64.NO_WRAP)));
        return new String(x.doFinal(Base64.decode(part[1], Base64.NO_WRAP)), StandardCharsets.UTF_8);
    }

    /** Opens an address. The key in it (t=…) goes in a header, when it's an online server; one for songs and
     *  covers only (s1.…) may stay. A home server on your Wi‑Fi reads it from the address. */
    static HttpURLConnection connect(String url) throws Exception {
        Uri u = Uri.parse(url);
        String t = "https".equalsIgnoreCase(u.getScheme()) ? u.getQueryParameter("t") : null;
        if (t == null || t.isEmpty() || t.startsWith("s1.")) return (HttpURLConnection) new URL(url).openConnection();
        StringBuilder rest = new StringBuilder();
        String q = u.getEncodedQuery();
        for (String p : (q == null ? "" : q).split("&")) if (!p.startsWith("t=") && !p.isEmpty()) rest.append(rest.length() == 0 ? "" : "&").append(p);
        HttpURLConnection c = (HttpURLConnection) new URL(u.buildUpon().encodedQuery(rest.length() == 0 ? null : rest.toString()).build().toString()).openConnection();
        c.setRequestProperty("Authorization", "Bearer " + t);
        c.setInstanceFollowRedirects(false);        // never on to somewhere else with it
        return c;
    }
}
