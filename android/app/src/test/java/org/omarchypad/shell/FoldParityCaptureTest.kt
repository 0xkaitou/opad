package org.omarchypad.shell

import android.graphics.Bitmap
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onRoot
import androidx.test.core.app.ApplicationProvider
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import uniffi.opad_core.DockBackgroundMode
import uniffi.opad_core.DockVisibilityMode
import uniffi.opad_core.WmLayoutMode
import java.io.File
import java.io.FileOutputStream

/**
 * Headless JVM Compose screenshot capture for all 18 canonical visual parity scenes
 * (`docs/PARITY-SCENES.json`) at exact Fold inner screen size (816x616 dp @ 2.0x = 1632x1232 px).
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w816dp-h616dp-xhdpi")
class FoldParityCaptureTest {

    @get:Rule
    val composeRule = createComposeRule()

    @Test
    fun captureAll18CanonicalParityScenes() {
        val outDirPath = System.getProperty("opad.parity.out")
            ?: File(System.getProperty("user.home"), "scratch/opad-parity/fold").absolutePath
        val outDir = File(outDirPath).apply { mkdirs() }
        val context = ApplicationProvider.getApplicationContext<android.content.Context>()

        lateinit var shell: ShellState

        composeRule.setContent {
            val scope = rememberCoroutineScope()
            shell = remember {
                ShellState(context, scope).apply {
                    animationsEnabled = false
                    selectTheme("stock:kanagawa", animate = false)
                }
            }
            OPadDesktopRoot(shell = shell)
        }

        fun capture(sceneId: String) {
            composeRule.waitForIdle()
            val bmp = composeRule.onRoot().captureToImage().asAndroidBitmap()
            FileOutputStream(File(outDir, "$sceneId.png")).use { fos ->
                bmp.compress(Bitmap.CompressFormat.PNG, 100, fos)
            }
        }

        // 01: Empty Kanagawa desktop + Waybar + frosted glassy Dock
        composeRule.runOnIdle {
            shell.updateDockVisibility(DockVisibilityMode.ALWAYS)
            shell.updateDockBackground(DockBackgroundMode.GLASSY)
            shell.activeModal = ShellModal.NONE
            shell.dismissWorkspacePreview()
            shell.showDockTerminalArrow = false
            shell.setupTuiActive = false
            shell.wallpaperTransitionOverrideProgress = null
        }
        capture("01-empty-desktop-dock")

        // 02: 3-pane BSP Dwindle (Terminal + Folio Files + Notes)
        composeRule.runOnIdle {
            shell.openTile("terminal", "Terminal")
            shell.openTile("files", "Files")
            shell.openTile("notes", "Notes")
        }
        capture("02-bsp-3pane")

        // 03: Floating workspace with active + inactive 30 dp titlebars
        composeRule.runOnIdle {
            shell.switchWorkspace(1)
            shell.openTile("terminal", "Terminal")
            shell.openTile("notes", "Notes")
            while (shell.activeWorkspace.layoutMode != WmLayoutMode.FLOATING) {
                shell.performAction(ShellAction.CycleLayout(false))
            }
            shell.notifications.clear()
        }
        capture("03-floating-titlebars")

        // 04: Scrolling workspace layout
        composeRule.runOnIdle {
            shell.switchWorkspace(2)
            shell.openTile("terminal", "Terminal")
            shell.openTile("files", "Files")
            while (shell.activeWorkspace.layoutMode != WmLayoutMode.SCROLLING) {
                shell.performAction(ShellAction.CycleLayout(false))
            }
            shell.notifications.clear()
        }
        capture("04-scrolling-layout")

        // Return to workspace 1 (BSP 3-pane) for overlays
        composeRule.runOnIdle {
            shell.switchWorkspace(0)
            shell.notifications.clear()
        }

        // 05: Omarchy Menu root (Super + Space)
        composeRule.runOnIdle { shell.activeModal = ShellModal.OMARCHY_MENU }
        capture("05-omarchy-menu-root")

        // 06: Theme Switcher Skewed Carousel (Super + Ctrl + T)
        composeRule.runOnIdle { shell.activeModal = ShellModal.THEME_SWITCHER }
        capture("06-theme-switcher")

        // 07: Plugin Store
        composeRule.runOnIdle { shell.activeModal = ShellModal.PLUGIN_STORE }
        capture("07-plugin-store")

        // 08: Workspace Hover Preview popup anchored below Waybar workspace 1 pill
        composeRule.runOnIdle {
            shell.activeModal = ShellModal.NONE
            shell.toggleWorkspacePreviewForPill(0)
        }
        capture("08-workspace-hover-preview")

        // 09: Settings — Hosts
        composeRule.runOnIdle {
            shell.dismissWorkspacePreview()
            shell.openSettings(SettingsTab.HOSTS)
        }
        capture("09-settings-hosts")

        // 10: Settings — Appearance
        composeRule.runOnIdle { shell.openSettings(SettingsTab.APPEARANCE) }
        capture("10-settings-appearance")

        // 11: Settings — Input
        composeRule.runOnIdle { shell.openSettings(SettingsTab.INPUT) }
        capture("11-settings-input")

        // 12: 24 dp drop-in notification above Keybindings sheet
        composeRule.runOnIdle {
            shell.activeModal = ShellModal.KEYBINDINGS
            shell.notifications.clear()
            shell.postNotification("Workspace layout set to tiling", null, OPadGlyphs.layoutTiling, persistent = true)
        }
        capture("12-notifications-keybindings")

        // 13: AppGrid overlay (Dock 3x3 / Super + A)
        composeRule.runOnIdle {
            shell.notifications.clear()
            shell.activeModal = ShellModal.APP_GRID
        }
        capture("13-app-grid")

        // 14: Open Charm-style Setup TUI inside translucent Terminal
        composeRule.runOnIdle {
            shell.activeModal = ShellModal.NONE
            shell.switchWorkspace(4)
            shell.openSetupTui()
        }
        capture("14-setup-tui")

        // 15: Slanted-cut -0.18 diagonal curtain-cut transition mid-frame (Kanagawa -> Tokyo Night)
        composeRule.runOnIdle {
            shell.setupTuiActive = false
            shell.switchWorkspace(5) // empty workspace so wallpaper transition is unobstructed
            shell.selectTheme("stock:tokyo-night", animate = true)
            shell.wallpaperTransitionOverrideProgress = 0.45f
        }
        capture("15-theme-transition-midframe")

        // Restore Kanagawa cleanly
        composeRule.runOnIdle {
            shell.wallpaperTransitionOverrideProgress = null
            shell.selectTheme("stock:kanagawa", animate = false)
        }

        // 16: Dock minimized window indicator & restore (Workspace 2 in Floating with Notes minimized)
        composeRule.runOnIdle {
            shell.switchWorkspace(1)
            val notesId = shell.activeWorkspace.tiles.firstOrNull { it.kind == "notes" }?.id
            if (notesId != null) {
                shell.focusTile(notesId)
                shell.performAction(ShellAction.MinimizeFocused)
            }
            shell.notifications.clear()
        }
        capture("16-dock-minimized-restore")

        // 17: Omarchy Lock Screen (Super + Ctrl + L)
        composeRule.runOnIdle {
            shell.performAction(ShellAction.OpenLockScreen)
        }
        capture("17-lock-screen")

        // 18: First-run Welcome Toasts + 14 dp Dock Terminal Arrow on empty workspace
        composeRule.runOnIdle {
            shell.unlockScreen()
            shell.switchWorkspace(5) // empty Kanagawa desktop
            shell.showWelcomeToastsAndArrow(staggered = false)
        }
        capture("18-welcome-toasts-dock-arrow")

        // 19: Omarchy ASCII Screensaver (Kanagawa accent logo on theme bg)
        composeRule.runOnIdle {
            shell.notifications.clear()
            shell.showDockTerminalArrow = false
            shell.startScreensaver()
        }
        capture("19-screensaver")
    }
}
