package org.omarchypad.shell

import java.net.URI

object ShieldsBlocker {
    private val blockedSuffixes = setOf(
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "google-analytics.com",
        "googletagmanager.com",
        "adservice.google.com",
        "pagead2.googlesyndication.com",
        "connect.facebook.net",
        "ads.twitter.com",
        "analytics.twitter.com",
        "adnxs.com",
        "criteo.com",
        "outbrain.com",
        "taboola.com",
        "scorecardresearch.com",
        "quantserve.com",
        "hotjar.com",
        "mixpanel.com",
        "segment.io",
        "amazon-adsystem.com",
        "pubmatic.com",
        "rubiconproject.com",
    )

    fun shouldBlock(url: String?, enabled: Boolean = true): Boolean {
        if (!enabled || url.isNullOrBlank()) return false
        val host = extractHost(url) ?: return false
        if (host == "localhost" || host == "127.0.0.1" || host.endsWith(".local")) return false
        if (AgentPairingProtocol.isTailscaleIpv4(host)) return false
        return blockedSuffixes.any { suffix -> host == suffix || host.endsWith(".$suffix") }
    }

    fun extractHost(url: String): String? {
        return runCatching { URI(url).host?.lowercase() }.getOrNull()
    }
}
