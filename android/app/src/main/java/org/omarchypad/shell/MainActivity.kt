package org.omarchypad.shell

import android.os.Bundle
import android.view.KeyEvent
import android.view.WindowManager
import androidx.fragment.app.FragmentActivity
import androidx.activity.compose.setContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.statusBars
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import uniffi.opad_core.BarPositionMode
import uniffi.opad_core.DockPositionMode
import uniffi.opad_core.WmRect

class MainActivity : FragmentActivity() {
    private var shellRef: ShellState? = null
    private val consumedKeyCodes = mutableSetOf<Int>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enterEdgeToEdgeDesktop()

        setContent {
            val scope = rememberCoroutineScope()
            val shell = remember { ShellState(applicationContext, scope) }
            shellRef = shell
            LaunchedEffect(shell) {
                shell.snapshotCaptureHook = { wsIdx ->
                    shell.snapshotCache.captureFromWindow(wsIdx, window, window.decorView)
                }
                shell.startControlApi()
            }
            LaunchedEffect(shell.stayAwake) {
                if (shell.stayAwake) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            }
            OPadDesktopRoot(shell = shell)
        }
    }

    override fun onDestroy() {
        shellRef?.stopControlApi()
        shellRef?.stopPairingServer()
        super.onDestroy()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) enterEdgeToEdgeDesktop()
    }

    private fun enterEdgeToEdgeDesktop() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val shell = shellRef
        if (shell != null) {
            if (event.action == KeyEvent.ACTION_UP && consumedKeyCodes.remove(event.keyCode)) {
                return true
            }
            if (event.action == KeyEvent.ACTION_DOWN) {
                if (shell.activeModal == ShellModal.SCREENSAVER) {
                    shell.wakeScreensaver(fromKey = true)
                    consumedKeyCodes.add(event.keyCode)
                    return true
                }
                shell.recordUserActivity()
                val isRightAlt = (event.metaState and KeyEvent.META_ALT_RIGHT_ON) != 0

                // Omarchy Menu modal navigation (Up/Down/Enter/Esc)
                if ((shell.activeModal == ShellModal.OMARCHY_MENU || shell.activeModal == ShellModal.APP_GRID || shell.activeModal == ShellModal.THEME_SWITCHER) &&
                    !event.isAltPressed && !event.isMetaPressed && !event.isCtrlPressed
                ) {
                    when (event.keyCode) {
                        KeyEvent.KEYCODE_DPAD_LEFT -> {
                            shell.emitMenuNav("left")
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_RIGHT -> {
                            shell.emitMenuNav("right")
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_UP -> {
                            shell.emitMenuNav("up")
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                        KeyEvent.KEYCODE_DPAD_DOWN -> {
                            shell.emitMenuNav("down")
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                        KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> {
                            shell.emitMenuNav("enter")
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                        KeyEvent.KEYCODE_ESCAPE -> {
                            shell.emitMenuNav("back")
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                    }
                }

                // Backtick -> Escape toggle (matching iPad GraveEscapePolicy)
                if (shell.graveAsEscape &&
                    event.keyCode == KeyEvent.KEYCODE_GRAVE &&
                    !event.isAltPressed && !event.isMetaPressed && !event.isCtrlPressed && !event.isShiftPressed
                ) {
                    if (shell.activeModal != ShellModal.NONE) {
                        shell.performAction(ShellAction.DismissOverlay)
                        consumedKeyCodes.add(event.keyCode)
                        return true
                    }
                    val focused = shell.activeWorkspace.tiles.firstOrNull { it.id == shell.activeWorkspace.focusedTileId }
                    if (focused?.kind == "terminal") {
                        shell.terminalControllers[focused.id]?.onUserInput(byteArrayOf(0x1B))
                        consumedKeyCodes.add(event.keyCode)
                        return true
                    }
                }

                val action = HardwareKeyRouter.resolve(
                    keyCode = event.keyCode,
                    isMetaPressed = event.isMetaPressed,
                    isAltPressed = event.isAltPressed,
                    isShiftPressed = event.isShiftPressed,
                    isCtrlPressed = event.isCtrlPressed,
                    leaderMode = shell.leaderMode,
                    overlayOpen = shell.activeModal != ShellModal.NONE ||
                        shell.activeBarPanel != null ||
                        shell.hoveredWorkspace != null,
                    isRightAltPressed = isRightAlt,
                )
                if (action != null) {
                    shell.performAction(action)
                    consumedKeyCodes.add(event.keyCode)
                    return true
                }

                // Route unhandled regular hardware/ADB keys directly into focused xterm.js terminal
                if (shell.activeModal == ShellModal.NONE &&
                    shell.activeBarPanel == null &&
                    !shell.setupTuiActive &&
                    !event.isMetaPressed &&
                    !event.isAltPressed
                ) {
                    val focused = shell.activeWorkspace.tiles.firstOrNull {
                        it.id == shell.activeWorkspace.focusedTileId
                    }
                    if (focused?.kind == "terminal") {
                        val ctrl = shell.terminalControllers[focused.id]
                        if (ctrl != null && ctrl.handleHardwareKey(event)) {
                            consumedKeyCodes.add(event.keyCode)
                            return true
                        }
                    }
                }
            }
        }
        return super.dispatchKeyEvent(event)
    }
}

@Composable
fun OPadDesktopRoot(shell: ShellState) {
    val theme = shell.currentTheme ?: return

    BoxWithConstraints(modifier = Modifier.fillMaxSize()) {
        val widthDp = maxWidth.value
        val heightDp = maxHeight.value
        LaunchedEffect(shell.screensaverIdleSeconds) {
            if (shell.screensaverIdleSeconds > 0 && !android.os.Build.FINGERPRINT.equals("robolectric", ignoreCase = true)) {
                while (true) {
                    kotlinx.coroutines.delay(5_000)
                    shell.checkScreensaverIdleTick()
                }
            }
        }

        val density = LocalDensity.current
        val view = LocalView.current
        val statusTopPx = WindowInsets.statusBars.getTop(density)
        val cutoutTopPx = WindowInsets.displayCutout.getTop(density)
        val ignoringTopPx = runCatching {
            val rootInsets = view.rootWindowInsets
            if (rootInsets != null) {
                val compat = WindowInsetsCompat.toWindowInsetsCompat(rootInsets, view)
                val sb = compat.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.statusBars()).top
                val dc = compat.getInsetsIgnoringVisibility(WindowInsetsCompat.Type.displayCutout()).top
                maxOf(sb, dc)
            } else 0
        }.getOrDefault(0)
        val realTopInsetDp = with(density) { maxOf(statusTopPx, cutoutTopPx, ignoringTopPx).toDp().value }
        // Match Samsung Fold status bar / Dynamic Island height (~40..52 dp on Fold, never paper-thin 26 dp)
        val effectiveBarHeightDp = maxOf(realTopInsetDp, 40f).coerceAtMost(52f)

        LaunchedEffect(widthDp, heightDp, effectiveBarHeightDp, shell.barHidden, shell.barPosition, shell.activeWorkspace.fullscreen) {
            shell.updateStageSize(widthDp, heightDp, effectiveBarHeightDp)
        }

        val fullBounds = WmRect(0.0, 0.0, widthDp.toDouble(), heightDp.toDouble())

        // 1. Edge-to-edge theme wallpaper with Omarchy 4.6 -0.18 slanted-cut transition
        val motion = rememberStockMotion(shell.animationsEnabled)

        WallpaperBackdrop(
            currentTheme = theme,
            currentWallpaper = shell.currentWallpaper,
            previousTheme = shell.previousTheme,
            previousWallpaper = shell.previousWallpaper,
            transitionEpoch = shell.themeTransitionEpoch,
            animationsEnabled = shell.animationsEnabled,
            overrideProgress = shell.wallpaperTransitionOverrideProgress,
        )

        if (CompactCoverPolicy.isCompactCover(widthDp)) {
            CompactCoverShell(shell = shell, theme = theme, barHeightDp = effectiveBarHeightDp)
            ShellModalOverlay(shell = shell, theme = theme)
            OsdPillOverlay(content = shell.osdContent, shell = shell, theme = theme, modifier = Modifier.align(Alignment.BottomCenter))
            NotificationsDeck(shell = shell, theme = theme, modifier = Modifier.align(Alignment.TopEnd))
            return@BoxWithConstraints
        }

        // 2. Window Stage (BSP Dwindle / Floating / Scrolling powered by Rust opad-core)
        WindowStage(shell = shell, theme = theme)

        // 3. 5-Zone Waybar (matched to real Fold status bar / Dynamic Island cutout height)
        if (!shell.barHidden && !shell.activeWorkspace.fullscreen) {
            Waybar(
                shell = shell,
                theme = theme,
                barHeightDp = effectiveBarHeightDp,
                modifier = Modifier.align(
                    if (shell.barPosition == BarPositionMode.BOTTOM) Alignment.BottomCenter else Alignment.TopCenter,
                ),
            )
        }

        // 4. Omarchy 4.6 Dock (36 dp icons, 48 dp slots, 44 dp glassy shelf)
        val dockAlignment = when (shell.dockPosition) {
            DockPositionMode.LEFT -> Alignment.CenterStart
            DockPositionMode.RIGHT -> Alignment.CenterEnd
            DockPositionMode.TOP -> Alignment.TopCenter
            DockPositionMode.BOTTOM -> Alignment.BottomCenter
        }
        DockView(
            shell = shell,
            theme = theme,
            stageBounds = fullBounds,
            modifier = Modifier.align(dockAlignment),
        )

        // 4b. First-run Dock Terminal Arrow (14 dp rise-in via StockMotionCompose.arrowIn)
        val dockGeom = shell.dockGeometry(fullBounds)
        AnimatedVisibility(
            visible = shell.showDockTerminalArrow && !dockGeom.tucked && shell.activeModal == ShellModal.NONE,
            enter = StockMotionCompose.arrowEnter(motion, density),
            exit = StockMotionCompose.arrowExit(motion),
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .padding(bottom = 58.dp, end = 192.dp),
        ) {
            DockTerminalArrow(shell = shell, theme = theme)
        }

        // 5. Workspace Hover Preview popup anchored below hovered Waybar workspace pill
        val hoveredWs = shell.hoveredWorkspace
        if (hoveredWs != null && shell.activeModal == ShellModal.NONE) {
            val previewLayout = shell.previewLayoutForWorkspace(hoveredWs)
            if (previewLayout != null) {
                WorkspaceHoverPreviewPopup(
                    shell = shell,
                    theme = theme,
                    workspaceIndex = hoveredWs,
                    layout = previewLayout,
                    modifier = Modifier.align(Alignment.TopStart),
                )
            }
        }

        // 5b. Waybar popovers (Calendar under Clock; Audio / Network / Power under right icons)
        val activeBarPanel = shell.activeBarPanel
        if (activeBarPanel != null && shell.activeModal == ShellModal.NONE) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .clickable(
                        interactionSource = remember { MutableInteractionSource() },
                        indication = null,
                        onClick = { shell.dismissBarPanel() },
                    ),
            ) {
                val panelTopPad = (effectiveBarHeightDp + 6f).dp
                if (activeBarPanel == BarPanelKind.CALENDAR) {
                    CalendarPopup(
                        shell = shell,
                        theme = theme,
                        modifier = Modifier
                            .align(Alignment.TopCenter)
                            .padding(top = panelTopPad),
                    )
                } else {
                    BarStatusPanel(
                        kind = activeBarPanel,
                        shell = shell,
                        theme = theme,
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .padding(top = panelTopPad, end = 8.dp),
                    )
                }
            }
        }

        // 6. Full-screen sharp 0 dp Omarchy modals (Menu, Settings, Themes, Plugin Store, Keybindings)
        ShellModalOverlay(shell = shell, theme = theme)

        // 6b. Sharp Omarchy touch QuickKeys accessory bar flush above Fold IME when Terminal is focused
        val focusedIsTerminal = shell.activeWorkspace.tiles
            .firstOrNull { it.id == shell.activeWorkspace.focusedTileId }?.kind == "terminal"
        val imeVisible = WindowInsets.ime.getBottom(density) > 0
        QuickKeysBar(
            shell = shell,
            theme = theme,
            visible = focusedIsTerminal && imeVisible && shell.activeModal == ShellModal.NONE && shell.activeBarPanel == null && !shell.setupTuiActive,
            modifier = Modifier.align(Alignment.BottomCenter),
        )

        // 6c. Sharp Omarchy swayosd-style OSD pill (volume / layout / copy)
        OsdPillOverlay(
            content = shell.osdContent,
            shell = shell,
            theme = theme,
            modifier = Modifier.align(Alignment.BottomCenter),
        )

        // 7. Omarchy 4.6 24 dp drop-in notifications (above modals, matching iPad)
        NotificationsDeck(
            shell = shell,
            theme = theme,
            modifier = Modifier.align(Alignment.TopEnd),
        )
    }
}
