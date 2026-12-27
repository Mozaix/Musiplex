import Foundation

/// The page Musiplex's built-in browser opens to (and its Home button goes to) on the Mac,
/// iPhone and iPad. Windows, Linux and Android use BROWSER_HOME in Client/musiplex.html.
enum BrowserHome {
    static let url = "https://spotdown.org"

    /// Advertisers known by name: blocked right away, before the big list is there.
    static let adHosts = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com", "google-analytics.com",
        "googletagmanager.com", "googletagservices.com", "adservice.google.com", "pagead2.googlesyndication.com",
        "amazon-adsystem.com", "adnxs.com", "adsrvr.org", "taboola.com", "outbrain.com", "criteo.com",
        "criteo.net", "pubmatic.com", "rubiconproject.com", "openx.net", "casalemedia.com", "scorecardresearch.com",
        "quantserve.com", "moatads.com", "adform.net", "smartadserver.com", "yieldmo.com", "media.net",
        "zedo.com", "propellerads.com", "popads.net", "popcash.net", "adsterra.com", "exoclick.com",
        "juicyads.com", "hilltopads.net", "onclickads.net", "trafficjunky.net", "mgid.com", "revcontent.com",
        "hotjar.com", "mouseflow.com", "fullstory.com", "facebook.net", "connect.facebook.net", "ads-twitter.com",
        "analytics.twitter.com", "bat.bing.com", "clarity.ms", "adcolony.com", "applovin.com", "unityads.unity3d.com",
        "chartbeat.com", "newrelic.com", "nr-data.net", "segment.io", "mixpanel.com", "branch.io",
        "onesignal.com", "pushwoosh.com", "a-ads.com", "coinzilla.com", "bidvertiser.com", "adcash.com",
    ]

    /// Common ad, tracker and pop-up networks (third-party loads only),
    /// blocked by the built-in browser on the Mac, iPhone and iPad.
    static let adRules: String = {
        let rules = adHosts.map { d in
            """
            {"trigger":{"url-filter":"^https?://([^/]+\\\\.)?\(d.replacingOccurrences(of: ".", with: "\\\\."))[/:]","load-type":["third-party"]},"action":{"type":"block"}}
            """
        }
        return "[" + rules.joined(separator: ",") + "]"
    }()
}
