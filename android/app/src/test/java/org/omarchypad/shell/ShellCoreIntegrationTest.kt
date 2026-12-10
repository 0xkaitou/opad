package org.omarchypad.shell

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import uniffi.opad_core.BarBackgroundMode
import uniffi.opad_core.DockBackgroundMode
import uniffi.opad_core.DockPositionMode
import uniffi.opad_core.DockVisibilityMode
import uniffi.opad_core.ShellJsonSettings
import uniffi.opad_core.WmEngine
import uniffi.opad_core.WmLayoutMode
import uniffi.opad_core.WmRect
import uniffi.opad_core.barCycleBackground
import uniffi.opad_core.barDefaultLayout
import uniffi.opad_core.computeWorkspacePreviewLayout
import uniffi.opad_core.coreVersion
import uniffi.opad_core.dockComputeGeometry
import uniffi.opad_core.installPluginManifestIntoConfig
import uniffi.opad_core.mergeShellJson
import uniffi.opad_core.parsePluginCatalog
import uniffi.opad_core.parseShellJson
import uniffi.opad_core.parseThemePalette
import java.io.File

class ShellCoreIntegrationTest {
    private fun nativeCoreAvailable(): Boolean {
        return runCatching { coreVersion() == "0.2.0" }.getOrDefault(false)
    }

    @Test
    fun rustCoreWmEngineDockBarAndShellJsonWorkOverUniFFI() {
        assumeTrue("Host libopad_core not on jna.library.path", nativeCoreAvailable())

        val engine = WmEngine()
        val area = WmRect(0.0, 26.0, 960.0, 1020.0)
        val t1 = engine.openTile("terminal", "Terminal", null, area)
        val t2 = engine.openTile("web", "Browser", "https://omarchy.org", area)
        assertNotNull(t1)
        assertNotNull(t2)

        val placements = engine.layoutPlacements(area)
        assertEquals(2, placements.size)
        assertEquals(WmLayoutMode.FLOATING, engine.cycleLayout(false, area))

        val preview = computeWorkspacePreviewLayout(engine.workspacePreviewInput(0u, area))
        assertEquals(1u, preview.workspaceId)
        assertEquals(2, preview.tiles.size)

        val dock = dockComputeGeometry(
            position = DockPositionMode.BOTTOM,
            visibility = DockVisibilityMode.ALWAYS,
            background = DockBackgroundMode.AUTO,
            itemCount = 7u,
            occupied = true,
            fullscreen = false,
            revealed = false,
            bounds = area,
        )
        assertEquals(36.0, dock.iconSize, 0.01)
        assertEquals(48.0, dock.slotSize, 0.01)
        assertEquals(44.0, dock.shelfHeight, 0.01)
        assertTrue(dock.showsShelf)
        assertFalse(dock.tucked)

        assertEquals(listOf("omarchy.clock"), barDefaultLayout().center)
        assertEquals(BarBackgroundMode.GLASSY, barCycleBackground(BarBackgroundMode.NONE))

        val merged = mergeShellJson(
            """{"version":1,"plugins":{"keep":true}}""",
            ShellJsonSettings(
                barPosition = "top",
                barBackground = "opaque",
                barHidden = false,
                dockPosition = "bottom",
                dockVisibility = "first-app",
                dockBackground = "auto",
                dockPinned = null,
                theme = "tokyo-night",
                workspaceLayout = "dwindle",
                windowOpacity = null,
                animationsEnabled = true,
            ),
        )
        assertTrue(merged.contains("\"keep\": true"))
        assertEquals("tokyo-night", parseShellJson(merged).theme)
    }

    @Test
    fun rustCoreParsesAll24StockThemesAndBundledPluginCatalog() {
        assumeTrue("Host libopad_core not on jna.library.path", nativeCoreAvailable())

        val repoRoot = File(System.getProperty("opad.repo.root") ?: "..")
        val themesDir = File(repoRoot, "Resources/Themes")
        assertTrue("Resources/Themes missing", themesDir.isDirectory)

        val themeDirs = themesDir.listFiles()?.filter { it.isDirectory }.orEmpty()
        assertEquals(24, themeDirs.size)
        for (dir in themeDirs) {
            val colors = File(dir, "colors.toml").readText()
            val palette = parseThemePalette(colors)
            assertEquals(16, palette.ansi.size)
        }

        val catalogFile = File(repoRoot, "catalog/plugins.json")
        val catalog = parsePluginCatalog(catalogFile.readText())
        assertTrue(catalog.plugins.size >= 8)
        val dracula = catalog.plugins.first { it.slug == "dracula" }
        val res = installPluginManifestIntoConfig("{}", dracula)
        assertEquals("dracula", res.themeSlug)
        assertTrue(res.installedSlugs.contains("dracula"))
    }
}
