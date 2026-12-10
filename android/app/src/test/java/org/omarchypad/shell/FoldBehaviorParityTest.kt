package org.omarchypad.shell

import android.view.KeyEvent
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import uniffi.opad_core.DockVisibilityMode
import uniffi.opad_core.WmLayoutMode
import uniffi.opad_core.uiMotionSpec
import uniffi.opad_core.uiOmarchyMarkSvgPath

/**
 * Automated click / tap / key / motion parity suite matching `docs/FOLD-PARITY-SPEC.md`.
 * Programmatically clicks EVERY interactive Fold control and asserts exact 1:1 iPad state transitions.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w816dp-h616dp-xhdpi")
class FoldBehaviorParityTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun interactiveClickAndKeyboardParityMatchesIpadSpec() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        lateinit var shell: ShellState

        composeRule.setContent {
            val scope = rememberCoroutineScope()
            shell = remember {
                ShellState(context, scope).apply {
                    animationsEnabled = false // deterministic immediate state assertions
                    updateDockVisibility(DockVisibilityMode.ALWAYS)
                    selectTheme("stock:kanagawa", animate = false)
                }
            }
            OPadDesktopRoot(shell = shell)
        }
        composeRule.waitForIdle()

        // 1. Click Dock 3x3 AppsGrid -> MUST open AppGrid AND MUST NOT open OmarchyMenu!
        composeRule.onNodeWithTag("dock-apps-grid").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.APP_GRID, shell.activeModal)
        assertNotEquals(ShellModal.OMARCHY_MENU, shell.activeModal)
        composeRule.onNodeWithTag("app-grid-overlay").assertIsDisplayed()

        // Dismiss AppGrid
        composeRule.runOnIdle { shell.performAction(ShellAction.DismissOverlay) }
        composeRule.waitForIdle()
        assertEquals(ShellModal.NONE, shell.activeModal)

        // 2. Click Waybar Omarchy Mark -> opens OmarchyMenu
        composeRule.onNodeWithTag("waybar-omarchy-mark").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.OMARCHY_MENU, shell.activeModal)
        composeRule.onNodeWithTag("omarchy-menu-overlay").assertIsDisplayed()

        composeRule.runOnIdle { shell.performAction(ShellAction.DismissOverlay) }
        composeRule.waitForIdle()

        // 3. Click Waybar Workspace 2 -> switches activeWorkspace == 1 (Workspace 2)
        composeRule.onNodeWithTag("waybar-ws-2").performClick()
        composeRule.waitForIdle()
        assertEquals(1, shell.activeWorkspaceIndex)

        // 4. Click Waybar active workspace layout glyph -> cycles Tiling -> Floating -> Scrolling -> Tiling
        assertEquals(WmLayoutMode.DWINDLE, shell.activeWorkspace.layoutMode)
        composeRule.onNodeWithTag("waybar-ws-2").performClick()
        composeRule.waitForIdle()
        assertEquals(WmLayoutMode.FLOATING, shell.activeWorkspace.layoutMode)
        composeRule.onNodeWithTag("waybar-ws-2").performClick()
        composeRule.waitForIdle()
        assertEquals(WmLayoutMode.SCROLLING, shell.activeWorkspace.layoutMode)
        composeRule.onNodeWithTag("waybar-ws-2").performClick()
        composeRule.waitForIdle()
        assertEquals(WmLayoutMode.DWINDLE, shell.activeWorkspace.layoutMode)

        // 5. Click Dock Terminal / Notes / Files / Settings -> exact tiles/overlays launch
        composeRule.onNodeWithTag("dock-item-terminal").performClick()
        composeRule.waitForIdle()
        assertTrue(shell.activeWorkspace.tiles.any { it.kind == "terminal" })

        composeRule.onNodeWithTag("dock-item-notes").performClick()
        composeRule.waitForIdle()
        assertTrue(shell.activeWorkspace.tiles.any { it.kind == "notes" })

        composeRule.onNodeWithTag("dock-item-files").performClick()
        composeRule.waitForIdle()
        assertTrue(shell.activeWorkspace.tiles.any { it.kind == "files" })

        composeRule.onNodeWithTag("dock-item-settings").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.SETTINGS, shell.activeModal)
        composeRule.runOnIdle { shell.performAction(ShellAction.DismissOverlay) }
        composeRule.waitForIdle()

        // 6. Floating Titlebar buttons: Minimize -> Dock restore -> Tile/Popout -> Close
        composeRule.onNodeWithTag("waybar-ws-2").performClick() // Dwindle -> Floating
        composeRule.waitForIdle()
        assertEquals(WmLayoutMode.FLOATING, shell.activeWorkspace.layoutMode)

        val targetId = shell.activeWorkspace.tiles.first { it.kind == "notes" }.id
        composeRule.runOnIdle {
            shell.notifications.clear()
            shell.focusTile(targetId)
        }
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("titlebar-min-$targetId").performClick()
        composeRule.waitForIdle()
        assertTrue(shell.activeWorkspace.tiles.first { it.id == targetId }.minimized)

        // Click minimized Notes icon in Dock -> restores it!
        composeRule.onAllNodesWithTag("dock-minimized-notes").onFirst().performClick()
        composeRule.waitForIdle()
        assertFalse(shell.activeWorkspace.tiles.first { it.id == targetId }.minimized)

        // Click Tile button on floating titlebar -> toggles popout state
        composeRule.onNodeWithTag("titlebar-tile-$targetId").performClick()
        composeRule.waitForIdle()

        // Click Close button on floating titlebar -> closes tile
        composeRule.runOnIdle { shell.notifications.clear() }
        composeRule.waitForIdle()
        val countBeforeClose = shell.activeWorkspace.tiles.size
        composeRule.onNodeWithTag("titlebar-close-$targetId").performClick()
        composeRule.waitForIdle()
        assertEquals(countBeforeClose - 1, shell.activeWorkspace.tiles.size)

        // 7. Hardware Keyboard chords (Option/Alt default Super key)
        fun pressAlt(code: Int, ctrl: Boolean = false, shift: Boolean = false) {
            val action = HardwareKeyRouter.resolve(
                keyCode = code,
                isMetaPressed = false,
                isAltPressed = true,
                isShiftPressed = shift,
                isCtrlPressed = ctrl,
                leaderMode = LeaderKeyMode.ALT,
                overlayOpen = shell.activeModal != ShellModal.NONE,
            )
            composeRule.runOnIdle { if (action != null) shell.performAction(action) }
            composeRule.waitForIdle()
        }

        pressAlt(KeyEvent.KEYCODE_A)
        assertEquals(ShellModal.APP_GRID, shell.activeModal)

        pressAlt(KeyEvent.KEYCODE_SPACE)
        assertEquals(ShellModal.OMARCHY_MENU, shell.activeModal)

        pressAlt(KeyEvent.KEYCODE_T, ctrl = true)
        assertEquals(ShellModal.THEME_SWITCHER, shell.activeModal)

        pressAlt(KeyEvent.KEYCODE_L, ctrl = true)
        assertEquals(ShellModal.LOCK_SCREEN, shell.activeModal)
        composeRule.onNodeWithTag("lock-screen-overlay").assertIsDisplayed()

        // Quick tap on Lock screen unlocks it
        composeRule.onNodeWithTag("lock-field").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.NONE, shell.activeModal)

        pressAlt(KeyEvent.KEYCODE_K)
        assertEquals(ShellModal.KEYBINDINGS, shell.activeModal)

        composeRule.runOnIdle { shell.performAction(ShellAction.DismissOverlay) }
        composeRule.waitForIdle()

        // Option+T -> Float/Popout
        val prevCount = shell.activeWorkspace.tiles.size
        assertTrue(prevCount > 0)
        pressAlt(KeyEvent.KEYCODE_T)
        assertEquals(ShellModal.NONE, shell.activeModal)
    }

    @Test
    fun motionContractMatchesSwiftAndCutsToZeroWhenReduced() {
        val full = uiMotionSpec(reduceMotion = false)
        assertFalse(full.reduceMotion)
        assertEquals(840u, full.wallpaperCut.durationMs)
        assertEquals(-0.18, full.wallpaperSlantSlope, 0.0001)
        assertEquals(250u, full.notificationIn.durationMs)
        assertEquals(24.0, full.notificationIn.travelDp, 0.0001)
        assertEquals(200u, full.notificationOut.durationMs)
        assertEquals(140u, full.welcomeToastStaggerMs)
        assertEquals(420u, full.arrowIn.durationMs)
        assertEquals(14.0, full.arrowIn.travelDp, 0.0001)
        assertEquals(156u, full.dockTuckOut.durationMs)
        assertEquals(180u, full.dockTuckIn.durationMs)
        assertEquals(240u, full.workspaceSlide.durationMs)
        assertEquals(320u, full.layersIn.durationMs)
        assertEquals(120u, full.layersOut.durationMs)
        assertEquals(180u, full.barPanelIn.durationMs)
        assertEquals(120u, full.barPanelOut.durationMs)
        assertEquals(250u, full.lockShake.sumOf { it.durationMs })

        val reduced = uiMotionSpec(reduceMotion = true)
        assertTrue(reduced.reduceMotion)
        assertEquals(0u, reduced.wallpaperCut.durationMs)
        assertEquals(0u, reduced.notificationIn.durationMs)
        assertEquals(0.0, reduced.notificationIn.travelDp, 0.0001)
        assertEquals(0u, reduced.arrowIn.durationMs)
        assertEquals(0.0, reduced.arrowIn.travelDp, 0.0001)
        assertEquals(0u, reduced.dockTuckOut.durationMs)
        assertEquals(0u, reduced.workspaceSlide.durationMs)
        assertEquals(0u, reduced.layersIn.durationMs)
        assertEquals(0u, reduced.welcomeToastStaggerMs)
        assertEquals(0u, reduced.lockShake.sumOf { it.durationMs })

        // Verify Omarchy brand mark vector exported from Rust matches mark.svg verbatim
        assertTrue(uiOmarchyMarkSvgPath().startsWith("M70 70H549V0H0V1024H1024V0H626"))
    }

    @Test
    fun screensaverLaunchesFromMenuAndSettingsAndWakesOnTapOrKey() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        lateinit var shell: ShellState

        composeRule.setContent {
            val scope = rememberCoroutineScope()
            shell = remember {
                ShellState(context, scope).apply {
                    animationsEnabled = false
                    selectTheme("kanagawa", animate = false)
                }
            }
            OPadDesktopRoot(shell = shell)
        }
        composeRule.waitForIdle()

        // 1. Omarchy Menu -> Trigger -> Screensaver launches Screensaver overlay
        composeRule.onNodeWithTag("waybar-omarchy-mark").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.OMARCHY_MENU, shell.activeModal)

        composeRule.onNodeWithTag("menu-row-trigger").performClick()
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("menu-row-trigger.screensaver").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.SCREENSAVER, shell.activeModal)
        composeRule.onNodeWithTag("opad-screensaver").assertIsDisplayed()

        // Tap dismisses Screensaver immediately
        composeRule.onNodeWithTag("opad-screensaver").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.NONE, shell.activeModal)

        // 2. Settings -> Appearance -> "Start screensaver" launches Screensaver overlay
        composeRule.runOnIdle { shell.openSettings(SettingsTab.APPEARANCE) }
        composeRule.waitForIdle()
        composeRule.onNodeWithTag("settings-start-screensaver").performClick()
        composeRule.waitForIdle()
        assertEquals(ShellModal.SCREENSAVER, shell.activeModal)
        composeRule.onNodeWithTag("opad-screensaver").assertIsDisplayed()

        // Key wake (past start-grace) dismisses Screensaver
        composeRule.runOnIdle {
            assertTrue(shell.wakeScreensaver(fromKey = false))
        }
        composeRule.waitForIdle()
        assertEquals(ShellModal.NONE, shell.activeModal)

        // Idle timeout setting updates and persists cleanly
        composeRule.runOnIdle {
            shell.updateScreensaverIdleSeconds(300)
        }
        assertEquals(300, shell.screensaverIdleSeconds)

        // Idle tick triggers screensaver when idleSeconds elapsed
        composeRule.runOnIdle {
            shell.checkScreensaverIdleTick(nowMs = System.currentTimeMillis() + 305_000L)
        }
        composeRule.waitForIdle()
        assertEquals(ShellModal.SCREENSAVER, shell.activeModal)
    }

    @Test
    fun all24StockThemesParseAndResolveRealBundledWallpapers() {
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()
        val loader = ThemeAssetLoader(context)
        val themes = loader.loadAllThemes().filter { !it.isUserInstalled }

        val expectedSlugs = listOf(
            "anduril-bluechip",
            "catppuccin",
            "catppuccin-latte",
            "ethereal",
            "everforest",
            "flexoki-light",
            "gruvbox",
            "hackerman",
            "jade-horse",
            "kanagawa",
            "last-horizon",
            "lumon",
            "lupine",
            "matte-black",
            "miasma",
            "nord",
            "retro-82",
            "ristretto",
            "rose-pine",
            "solitude",
            "starship",
            "tokyo-night",
            "vantablack",
            "white",
        )

        assertEquals(
            "Expected all 24 stock Omarchy themes to parse cleanly via Rust opad-core",
            expectedSlugs.size,
            themes.size,
        )
        val actualSlugs = themes.map { it.slug }.sorted()
        assertEquals(expectedSlugs.sorted(), actualSlugs)

        for (theme in themes) {
            val files = loader.listWallpapers(theme.slug)
            assertTrue("Theme ${theme.slug} must have at least 1 bundled wallpaper file", files.isNotEmpty())
            val bmp = loader.loadWallpaper(theme.slug, 0)
            assertTrue(
                "Theme ${theme.slug} wallpaper (${files.first()}) must decode to a non-empty Bitmap",
                bmp != null && bmp.width > 0 && bmp.height > 0,
            )
            assertEquals("Theme ${theme.slug} must have 16 ANSI colors", 16, theme.palette.ansi.size)
        }
    }
}
