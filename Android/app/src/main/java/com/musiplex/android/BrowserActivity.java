package com.musiplex.android;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.DownloadManager;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.os.Environment;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.inputmethod.EditorInfo;
import android.view.inputmethod.InputMethodManager;
import android.webkit.CookieManager;
import android.webkit.URLUtil;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;

/**
 * Musiplex's built-in browser (like the Mac's and Windows'): back, forward, reload, home and an
 * address bar. It opens at the home page set in the Musiplex page (BROWSER_HOME). While Focus
 * is on, its websites don't open here either. Ads, trackers and pop-ups are blocked (AdBlock). Downloads go to the phone's Downloads folder.
 */
public class BrowserActivity extends Activity {
    private static final int BG = Color.parseColor("#15171b"), PANEL = Color.parseColor("#1e2126"),
            FIELD = Color.parseColor("#33373e"), TEXT = Color.parseColor("#f3f4f6");
    private WebView web;
    private EditText address;
    private ProgressBar bar;
    private TextView back, forward, reload, shield;
    /** The site on the screen; read from WebView's own threads. */
    private volatile String page;
    private volatile boolean blocking;
    private String home = "https://www.google.com";

    @SuppressLint("SetJavaScriptEnabled")
    @Override
    protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        getWindow().setStatusBarColor(PANEL);
        getWindow().setNavigationBarColor(BG);
        String h = getIntent().getStringExtra("home");
        if (h != null && (h.startsWith("https://") || h.startsWith("http://"))) home = h;

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(BG);

        LinearLayout top = new LinearLayout(this);
        top.setOrientation(LinearLayout.HORIZONTAL);
        top.setGravity(Gravity.CENTER_VERTICAL);
        top.setBackgroundColor(PANEL);
        top.setPadding(dp(4), dp(6), dp(8), dp(6));
        TextView close = button("✕", "Close browser", v -> finish());
        back = button("‹", "Back", v -> { if (web.canGoBack()) web.goBack(); });
        forward = button("›", "Forward", v -> { if (web.canGoForward()) web.goForward(); });
        reload = button("⟳", "Reload", v -> { if (web.getProgress() < 100) web.stopLoading(); else web.reload(); });
        TextView homeButton = button("⌂", "Home", v -> go(home));
        address = new EditText(this);
        address.setSingleLine(true);
        address.setTextColor(TEXT);
        address.setHintTextColor(Color.parseColor("#a9aeb8"));
        address.setHint("Search or enter a site");
        address.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        address.setImeOptions(EditorInfo.IME_ACTION_GO);
        address.setInputType(android.text.InputType.TYPE_TEXT_VARIATION_URI | android.text.InputType.TYPE_CLASS_TEXT);
        address.setSelectAllOnFocus(true);
        GradientDrawable pill = new GradientDrawable();
        pill.setColor(FIELD);
        pill.setCornerRadius(dp(18));
        address.setBackground(pill);
        address.setPadding(dp(14), dp(8), dp(14), dp(8));
        address.setOnEditorActionListener((v, id, e) -> {
            if (id == EditorInfo.IME_ACTION_GO || (e != null && e.getKeyCode() == KeyEvent.KEYCODE_ENTER)) {
                go(address.getText().toString());
                address.clearFocus();
                InputMethodManager im = (InputMethodManager) getSystemService(INPUT_METHOD_SERVICE);
                if (im != null) im.hideSoftInputFromWindow(address.getWindowToken(), 0);
                return true;
            }
            return false;
        });
        top.addView(close);
        top.addView(back);
        top.addView(forward);
        top.addView(reload);
        top.addView(homeButton);
        blocking = AdBlock.on(this);
        AdBlock.start(this);
        shield = button("⛨", "Ad blocker", v -> {
            blocking = !blocking;
            AdBlock.set(this, blocking);
            Toast.makeText(this, blocking ? "Ads, trackers and pop-ups are blocked" : "Ads are allowed", Toast.LENGTH_SHORT).show();
            refresh();
            web.reload();
        });
        top.addView(shield);
        top.addView(address, new LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1));
        root.addView(top, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT));

        bar = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        bar.setMax(100);
        bar.setProgressTintList(android.content.res.ColorStateList.valueOf(getSharedPreferences("look", MODE_PRIVATE).getInt("accent", Color.parseColor("#a6e3ff"))));
        bar.setVisibility(View.GONE);
        root.addView(bar, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(3)));

        web = new WebView(this);
        web.setBackgroundColor(Color.WHITE);
        WebSettings s = web.getSettings();
        s.setJavaScriptEnabled(true);
        s.setDomStorageEnabled(true);
        s.setLoadWithOverviewMode(true);
        s.setUseWideViewPort(true);
        s.setBuiltInZoomControls(true);
        s.setDisplayZoomControls(false);
        s.setSupportMultipleWindows(true);        // onCreateWindow: links open here, pop-ups don't open
        s.setJavaScriptCanOpenWindowsAutomatically(false);
        CookieManager.getInstance().setAcceptCookie(true);
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, true);
        web.setWebViewClient(new WebViewClient() {
            @Override
            public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                if (!blocking || request.isForMainFrame() || !AdBlock.blocks(request.getUrl(), page)) return null;
                return new WebResourceResponse("text/plain", "utf-8", new java.io.ByteArrayInputStream(new byte[0]));
            }

            @Override
            public void onPageCommitVisible(WebView view, String url) {
                if (blocking && !AdBlock.hideScript().isEmpty()) view.evaluateJavascript(AdBlock.hideScript(), null);
            }

            @Override
            public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                Uri u = request.getUrl();
                String scheme = u.getScheme() == null ? "" : u.getScheme();
                if (!scheme.equals("http") && !scheme.equals("https")) {     // mailto:, tel:, app links
                    try { startActivity(new Intent(Intent.ACTION_VIEW, u)); } catch (Exception ignored) {}
                    return true;
                }
                if (request.isForMainFrame() && FocusGuard.blocksSite(BrowserActivity.this, u.getHost())) {
                    Toast.makeText(BrowserActivity.this, "Blocked by Focus mode", Toast.LENGTH_SHORT).show();
                    return true;
                }
                return false;
            }

            @Override
            public void onPageStarted(WebView view, String url, Bitmap icon) {
                if (FocusGuard.blocksSite(BrowserActivity.this, Uri.parse(url).getHost())) {
                    view.stopLoading();
                    Toast.makeText(BrowserActivity.this, "Blocked by Focus mode", Toast.LENGTH_SHORT).show();
                    if (view.canGoBack()) view.goBack(); else view.loadUrl("about:blank");
                    return;
                }
                page = site(url);
                if (!address.hasFocus()) address.setText(url);
                refresh();
            }

            @Override
            public void onPageFinished(WebView view, String url) {
                if (!address.hasFocus() && !"about:blank".equals(url)) address.setText(url);
                refresh();
            }

            @Override
            public void doUpdateVisitedHistory(WebView view, String url, boolean reload) {
                refresh();
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            /** A page wants a new window. A link you tapped opens here; one the page opened by itself doesn't. */
            @Override
            public boolean onCreateWindow(WebView view, boolean dialog, boolean tapped, android.os.Message answer) {
                WebView hidden = new WebView(BrowserActivity.this);       // only to learn where it wants to go
                hidden.setWebViewClient(new WebViewClient() {
                    @Override
                    public boolean shouldOverrideUrlLoading(WebView v, WebResourceRequest to) {
                        Uri u = to.getUrl();
                        v.post(v::destroy);
                        if (!"http".equals(u.getScheme()) && !"https".equals(u.getScheme())) return true;
                        if (blocking && (!tapped || AdBlock.blocks(u, page))) {
                            Toast.makeText(BrowserActivity.this, "Pop-up blocked", Toast.LENGTH_SHORT).show();
                        } else {
                            web.loadUrl(u.toString());
                        }
                        return true;
                    }
                });
                ((WebView.WebViewTransport) answer.obj).setWebView(hidden);
                answer.sendToTarget();
                return true;
            }

            @Override
            public void onProgressChanged(WebView view, int p) {
                bar.setProgress(p);
                bar.setVisibility(p < 100 ? View.VISIBLE : View.GONE);
                reload.setText(p < 100 ? "✕" : "⟳");
            }
        });
        web.setDownloadListener((url, agent, disposition, mime, length) -> {
            try {
                String name = URLUtil.guessFileName(url, disposition, mime);
                DownloadManager.Request r = new DownloadManager.Request(Uri.parse(url));
                r.setMimeType(mime);
                String cookies = CookieManager.getInstance().getCookie(url);
                if (cookies != null) r.addRequestHeader("Cookie", cookies);
                r.addRequestHeader("User-Agent", agent);
                r.setTitle(name);
                r.setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED);
                // Music goes to Music › Floaters (and on to your server); anything else to Downloads.
                boolean music = Floaters.isAudio(name) || (mime != null && mime.startsWith("audio/"));
                if (music && !Floaters.isAudio(name)) {
                    String ext = android.webkit.MimeTypeMap.getSingleton().getExtensionFromMimeType(mime);
                    if (ext != null && Floaters.isAudio("x." + ext)) name = name.replaceAll("\\.[^.]*$", "") + "." + ext; else music = false;
                }
                if (music) Floaters.folder().mkdirs();
                r.setTitle(name);
                r.setDestinationInExternalPublicDir(music ? Environment.DIRECTORY_MUSIC : Environment.DIRECTORY_DOWNLOADS,
                        music ? "Floaters/" + name : name);
                DownloadManager dm = (DownloadManager) getSystemService(DOWNLOAD_SERVICE);
                if (dm != null) dm.enqueue(r);
                Toast.makeText(this, "Downloading " + name + (music ? " to Floaters" : " to Downloads"), Toast.LENGTH_SHORT).show();
            } catch (Exception e) {
                Toast.makeText(this, "Couldn't download that", Toast.LENGTH_SHORT).show();
            }
        });
        root.addView(web, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1));
        setContentView(root);

        if (saved != null) web.restoreState(saved);
        if (web.getUrl() == null) go(home);
        refresh();
    }

    @Override
    protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        web.saveState(out);
    }

    @Override
    public void onBackPressed() {
        if (web.canGoBack()) web.goBack(); else finish();
    }

    @Override
    protected void onDestroy() {
        if (web != null) {
            web.stopLoading();
            web.destroy();
        }
        super.onDestroy();
    }

    private void go(String text) {
        String t = text == null ? "" : text.trim();
        if (t.isEmpty()) return;
        String url;
        if (t.startsWith("http://") || t.startsWith("https://")) url = t;
        else if (t.contains(".") && !t.contains(" ")) url = "https://" + t;
        else url = "https://www.google.com/search?q=" + Uri.encode(t);
        web.loadUrl(url);
    }

    private static String site(String url) {
        String h = Uri.parse(url).getHost();
        return h == null ? null : h.toLowerCase(java.util.Locale.ROOT).replaceFirst("^(www|m)\\.", "");
    }

    private void refresh() {
        if (web == null) return;
        shield.setAlpha(blocking ? 1f : 0.35f);
        back.setAlpha(web.canGoBack() ? 1f : 0.35f);
        forward.setAlpha(web.canGoForward() ? 1f : 0.35f);
    }

    private TextView button(String label, String description, View.OnClickListener click) {
        TextView b = new TextView(this);
        b.setText(label);
        b.setContentDescription(description);
        b.setTextColor(TEXT);
        b.setTextSize(TypedValue.COMPLEX_UNIT_SP, 20);
        b.setGravity(Gravity.CENTER);
        b.setOnClickListener(click);
        TypedValue ripple = new TypedValue();
        getTheme().resolveAttribute(android.R.attr.selectableItemBackgroundBorderless, ripple, true);
        b.setBackgroundResource(ripple.resourceId);
        b.setLayoutParams(new LinearLayout.LayoutParams(dp(40), dp(40)));
        return b;
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }
}
