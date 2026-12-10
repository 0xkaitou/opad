package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.net.HttpURLConnection
import java.net.URL

class Slice3ParityTests {
    @Test
    fun controlApiServerHandlesStatusWorkspaceThemeOpenAndLogOverLoopback() {
        var ws = 0
        var theme = "tokyo-night"
        val opened = mutableListOf<String>()
        var sentKeys = ""
        val delegate = object : ControlApiDelegate {
            override fun statusJson(): String = """{"ok":true,"workspace":${ws + 1},"theme":"$theme"}"""
            override fun switchWorkspace(index: Int): Boolean { ws = index; return true }
            override fun selectTheme(slug: String): Boolean { theme = slug; return true }
            override fun openTile(kind: String, title: String?, address: String?): Boolean { opened += kind; return true }
            override fun closeFocused(): Boolean = true
            override fun openModal(name: String): Boolean = true
            override fun sendTextToTerminal(text: String): Boolean { sentKeys = text; return true }
            override fun recentLogJson(): String = """{"ok":true,"entries":["boot"]}"""
        }

        ControlApiServer(delegate = delegate, port = 0).use { srv ->
            val port = srv.start()
            assertTrue(port > 0)

            val st = URL("http://127.0.0.1:$port/status").openConnection() as HttpURLConnection
            assertEquals(200, st.responseCode)
            assertTrue(st.inputStream.bufferedReader().readText().contains("tokyo-night"))

            val wsConn = URL("http://127.0.0.1:$port/workspace").openConnection() as HttpURLConnection
            wsConn.requestMethod = "POST"
            wsConn.doOutput = true
            wsConn.outputStream.use { it.write("""{"workspace":3}""".toByteArray()) }
            assertEquals(200, wsConn.responseCode)
            assertEquals(2, ws)

            val themeConn = URL("http://127.0.0.1:$port/theme").openConnection() as HttpURLConnection
            themeConn.requestMethod = "POST"
            themeConn.doOutput = true
            themeConn.outputStream.use { it.write("""{"slug":"kanagawa"}""".toByteArray()) }
            assertEquals(200, themeConn.responseCode)
            assertEquals("kanagawa", theme)

            val openConn = URL("http://127.0.0.1:$port/open").openConnection() as HttpURLConnection
            openConn.requestMethod = "POST"
            openConn.doOutput = true
            openConn.outputStream.use { it.write("""{"kind":"viewer"}""".toByteArray()) }
            assertEquals(200, openConn.responseCode)
            assertEquals(listOf("viewer"), opened)

            val keysConn = URL("http://127.0.0.1:$port/keys").openConnection() as HttpURLConnection
            keysConn.requestMethod = "POST"
            keysConn.doOutput = true
            keysConn.outputStream.use { it.write("{\"text\":\"help\\r\"}".toByteArray()) }
            assertEquals(200, keysConn.responseCode)
            assertEquals("help\r", sentKeys)
        }
    }

    @Test
    fun shieldsBlockerBlocksTrackersAndAllowsLocalAndTailscale() {
        assertTrue(ShieldsBlocker.shouldBlock("https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js"))
        assertTrue(ShieldsBlocker.shouldBlock("https://www.google-analytics.com/analytics.js"))
        assertFalse(ShieldsBlocker.shouldBlock("https://omarchy.org/"))
        assertFalse(ShieldsBlocker.shouldBlock("http://127.0.0.1:8491/status"))
        assertFalse(ShieldsBlocker.shouldBlock("http://100.64.10.20:8080/"))
        assertFalse(ShieldsBlocker.shouldBlock("https://doubleclick.net/ad", enabled = false))
    }

    @Test
    fun emojiCatalogLoaderParsesBundledCatalogAndFilters() {
        val repoRoot = System.getProperty("opad.repo.root") ?: ".."
        val catalogFile = File(repoRoot, "Resources/Catalog/emojis.json")
        assertTrue("Expected bundled emojis.json at ${catalogFile.absolutePath}", catalogFile.isFile)
        val items = EmojiCatalogLoader.parseJson(catalogFile.readText())
        assertTrue("Expected >1000 emojis parsed, got ${items.size}", items.size > 1000)
        val rockets = EmojiCatalogLoader.filter(items, "rocket")
        assertTrue(rockets.isNotEmpty())
        assertTrue(rockets.any { it.keywords.contains("rocket", ignoreCase = true) })
    }

    @Test
    fun serviceLogAndWaybarWidgetParserAndCompactCoverPolicy() {
        val log = ServiceLogStore(maxEntries = 3)
        log.write("a", "1")
        log.write("b", "2")
        log.write("c", "3")
        log.write("d", "4")
        assertEquals(3, log.entries.size)
        assertTrue(log.entries.first().contains("[b] 2"))

        val w = WaybarWidgetParser.parseJsonLine("cpu", """{"text":"CPU 12%","tooltip":"Load 0.4","class":"ok"}""")
        assertNotNull(w)
        assertEquals("CPU 12%", w!!.text)
        assertEquals("ok", w.cssClass)

        assertTrue(CompactCoverPolicy.isCompactCover(390f))
        assertFalse(CompactCoverPolicy.isCompactCover(816f))
    }
}
