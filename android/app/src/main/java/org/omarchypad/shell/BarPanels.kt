package org.omarchypad.shell

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.provider.Settings
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.net.Inet4Address
import java.net.NetworkInterface

enum class BarPanelKind(val title: String) {
    CALENDAR("Calendar"),
    NETWORK("Network"),
    AUDIO("Audio"),
    POWER("Power"),
}

/**
 * 1:1 port of iPad `App/BarPanels.swift`:
 * Sharp 0 dp Omarchy Waybar dropdown popovers (Audio / Network / Power) anchored top-right,
 * 320 dp wide, opaque theme.bg, 2 dp accent border, StockMotionCompose.barPanelEnter/Exit.
 */
@Composable
fun BarStatusPanel(
    kind: BarPanelKind,
    shell: ShellState,
    theme: LoadedTheme,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    AnimatedVisibility(
        visible = true,
        enter = StockMotionCompose.barPanelEnter(motion),
        exit = StockMotionCompose.barPanelExit(motion),
        modifier = modifier.testTag("bar-panel-${kind.title.lowercase()}"),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .width(320.dp)
                .background(theme.bg)
                .border(2.dp, theme.accent)
                .clickable(
                    interactionSource = remember { MutableInteractionSource() },
                    indication = null,
                    onClick = {},
                )
                .padding(14.dp),
        ) {
            when (kind) {
                BarPanelKind.AUDIO -> AudioBarPanelBody(shell = shell, theme = theme)
                BarPanelKind.NETWORK -> NetworkBarPanelBody(shell = shell, theme = theme)
                BarPanelKind.POWER -> PowerBarPanelBody(shell = shell, theme = theme)
                BarPanelKind.CALENDAR -> Unit
            }
        }
    }
}

@Composable
private fun PanelHeroRow(
    glyph: String,
    title: String,
    caption: String,
    shell: ShellState,
    theme: LoadedTheme,
    trailing: @Composable () -> Unit = {},
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth(),
    ) {
        NerdIcon(
            glyph = glyph,
            color = theme.fg,
            typeface = shell.assets.nerdTypeface,
            boxSize = 28.dp,
            inkSize = 20.dp,
        )
        Spacer(Modifier.width(12.dp))
        Column(
            verticalArrangement = Arrangement.spacedBy(2.dp),
            modifier = Modifier.weight(1f),
        ) {
            Text(
                text = title,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
            )
            Text(
                text = caption.uppercase(),
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.sp,
                maxLines = 1,
            )
        }
        trailing()
    }
}

@Composable
private fun PanelDivider(theme: LoadedTheme) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(1.dp)
            .background(theme.fg.copy(alpha = 0.14f)),
    )
}

@Composable
private fun PanelToggle(
    checked: Boolean,
    theme: LoadedTheme,
    onToggle: () -> Unit,
) {
    Box(
        modifier = Modifier
            .width(30.dp)
            .height(16.dp)
            .background(if (checked) theme.accent else theme.fg.copy(alpha = 0.16f))
            .border(1.dp, if (checked) theme.accent else theme.fg.copy(alpha = 0.35f))
            .clickable { onToggle() }
            .padding(2.dp),
    ) {
        Box(
            modifier = Modifier
                .size(10.dp)
                .align(if (checked) Alignment.CenterEnd else Alignment.CenterStart)
                .background(if (checked) theme.bg else theme.fg),
        )
    }
}

@Composable
private fun InfoPairsRow(
    pairs: List<Pair<String, String>>,
    shell: ShellState,
    theme: LoadedTheme,
) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for ((label, value) in pairs) {
            Row(
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Text(
                    text = label,
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 11.sp,
                    maxLines = 1,
                )
                Text(
                    text = value,
                    color = theme.fg,
                    fontFamily = shell.fontFamily,
                    fontSize = 11.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@Composable
private fun AudioBarPanelBody(shell: ShellState, theme: LoadedTheme) {
    val context = LocalContext.current
    val audioManager = remember { context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager }
    val maxVol = remember(audioManager) {
        audioManager?.getStreamMaxVolume(AudioManager.STREAM_MUSIC)?.coerceAtLeast(1) ?: 15
    }
    val initialFrac = remember(audioManager, maxVol) {
        val cur = audioManager?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: (maxVol / 2)
        (cur.toFloat() / maxVol.toFloat()).coerceIn(0f, 1f)
    }
    var volume by remember { mutableFloatStateOf(initialFrac) }
    var muted by remember { mutableStateOf(initialFrac <= 0.001f) }
    var savedVolume by remember { mutableFloatStateOf(initialFrac.coerceAtLeast(0.5f)) }

    fun applyVolume(v: Float) {
        val clamped = v.coerceIn(0f, 1f)
        volume = clamped
        muted = clamped <= 0.001f
        if (!muted) savedVolume = clamped
        runCatching {
            audioManager?.setStreamVolume(
                AudioManager.STREAM_MUSIC,
                (clamped * maxVol).toInt().coerceIn(0, maxVol),
                0,
            )
        }
        val pctNow = (clamped * 100f).toInt()
        shell.showOsd(
            glyph = if (muted || pctNow == 0) OPadGlyphs.bar.volumeMuted else OPadGlyphs.bar.volumeHigh,
            label = if (muted || pctNow == 0) "Muted" else "$pctNow%",
            progress = clamped,
        )
    }

    val pct = ((if (muted) 0f else volume) * 100f).toInt()
    val glyph = when {
        muted || pct == 0 -> OPadGlyphs.bar.volumeMuted
        pct < 50 -> OPadGlyphs.bar.volumeLow
        else -> OPadGlyphs.bar.volumeHigh
    }

    PanelHeroRow(
        glyph = glyph,
        title = "Audio",
        caption = if (muted) "Muted" else "Media · $pct%",
        shell = shell,
        theme = theme,
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = "Sound",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
            )
            PanelToggle(checked = !muted, theme = theme) {
                if (muted) applyVolume(savedVolume) else applyVolume(0f)
            }
        }
    }

    PanelDivider(theme)

    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(
                text = "OUTPUT",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 1.sp,
            )
            Text(
                text = "$pct%",
                color = theme.fgMuted,
                fontFamily = shell.fontFamily,
                fontSize = 10.sp,
                fontWeight = FontWeight.Bold,
            )
        }

        // Sharp Omarchy volume slider (matching iPad PanelSlider)
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(18.dp)
                .pointerInput(Unit) {
                    detectTapGestures { offset ->
                        applyVolume(offset.x / size.width.toFloat().coerceAtLeast(1f))
                    }
                }
                .pointerInput(Unit) {
                    detectHorizontalDragGestures { change, _ ->
                        change.consume()
                        applyVolume(change.position.x / size.width.toFloat().coerceAtLeast(1f))
                    }
                },
            contentAlignment = Alignment.CenterStart,
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(6.dp)
                    .background(theme.fg.copy(alpha = 0.14f)),
            )
            Box(
                modifier = Modifier
                    .fillMaxWidth(if (muted) 0f else volume)
                    .height(6.dp)
                    .background(theme.accent),
            )
        }
    }

    PanelDivider(theme)

    Row(
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable {
                shell.dismissBarPanel()
                shell.openSettings(SettingsTab.APPEARANCE)
            },
    ) {
        Text(
            text = "Device Speakers",
            color = theme.fg,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
        )
        Text(
            text = "ACTIVE",
            color = theme.accent,
            fontFamily = shell.fontFamily,
            fontSize = 10.sp,
            fontWeight = FontWeight.Bold,
        )
    }
}

@Composable
private fun NetworkBarPanelBody(shell: ShellState, theme: LoadedTheme) {
    val context = LocalContext.current
    val cm = remember { context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager }
    val caps = remember(cm) { runCatching { cm?.getNetworkCapabilities(cm.activeNetwork) }.getOrNull() }
    val transport = when {
        caps == null -> "Offline"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "Ethernet"
        caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "Cellular"
        else -> "Connected"
    }
    val connected = caps != null
    val ipAddr = remember { readLocalIpv4() ?: "—" }
    val downMbps = caps?.linkDownstreamBandwidthKbps?.let { "${it / 1000} Mbps" } ?: "—"

    PanelHeroRow(
        glyph = if (connected) OPadGlyphs.wifi else OPadGlyphs.wifiOff,
        title = if (connected) transport else "Offline",
        caption = if (connected) "Connected" else "No active network",
        shell = shell,
        theme = theme,
    )

    PanelDivider(theme)

    val tailscaleIp = remember { AgentPairingProtocol.detectLocalAddresses().tailscaleIp }
    InfoPairsRow(
        pairs = listOf(
            "Status" to if (connected) "Online" else "Offline",
            "Transport" to transport,
            "IP Address" to ipAddr,
            "Tailscale VPN" to (tailscaleIp ?: "Not connected"),
            "Downlink" to downMbps,
        ),
        shell = shell,
        theme = theme,
    )

    PanelDivider(theme)

    Row(
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable {
                shell.dismissBarPanel()
                runCatching {
                    context.startActivity(
                        Intent(Settings.ACTION_WIFI_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                    )
                }.onFailure {
                    shell.openSettings(SettingsTab.HOSTS)
                }
            },
    ) {
        Text(
            text = "Open Android Wi-Fi Settings",
            color = theme.fg,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
        )
        Text(
            text = "→",
            color = theme.accent,
            fontFamily = shell.fontFamily,
            fontSize = 12.sp,
            fontWeight = FontWeight.Bold,
        )
    }
}

@Composable
private fun PowerBarPanelBody(shell: ShellState, theme: LoadedTheme) {
    val context = LocalContext.current
    val batteryIntent = remember {
        context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
    }
    val level = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, 100) ?: 100
    val scale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, 100)?.coerceAtLeast(1) ?: 100
    val pct = ((level * 100f) / scale).toInt().coerceIn(0, 100)
    val status = batteryIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
    val charging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
    val stateLabel = when (status) {
        BatteryManager.BATTERY_STATUS_CHARGING -> "Charging"
        BatteryManager.BATTERY_STATUS_FULL -> "Full"
        BatteryManager.BATTERY_STATUS_DISCHARGING -> "Discharging"
        else -> "Ready"
    }
    val tempC = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0)?.let {
        if (it > 0) String.format("%.1f °C", it / 10f) else "—"
    } ?: "—"

    PanelHeroRow(
        glyph = OPadGlyphs.battery(pct, charging),
        title = "Battery",
        caption = stateLabel,
        shell = shell,
        theme = theme,
    ) {
        Text(
            text = "$pct%",
            color = theme.fg,
            fontFamily = shell.fontFamily,
            fontSize = 22.sp,
            fontWeight = FontWeight.Bold,
        )
    }

    // 8 dp PowerBar (matching iPad App/BarPanels.swift PowerBar)
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .height(8.dp)
            .background(theme.fg.copy(alpha = 0.12f)),
    ) {
        Box(
            modifier = Modifier
                .fillMaxWidth(pct / 100f)
                .height(8.dp)
                .background(theme.fg),
        )
    }

    InfoPairsRow(
        pairs = listOf(
            "State" to stateLabel,
            "Charge" to "$pct%",
            "Power" to if (charging) "External" else "Battery",
            "Thermal" to tempC,
        ),
        shell = shell,
        theme = theme,
    )

    PanelDivider(theme)

    Row(
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable { shell.toggleStayAwake() },
    ) {
        Text(
            text = "Stay awake",
            color = theme.fgMuted,
            fontFamily = shell.fontFamily,
            fontSize = 11.sp,
        )
        PanelToggle(checked = shell.stayAwake, theme = theme) {
            shell.toggleStayAwake()
        }
    }
}

private fun readLocalIpv4(): String? {
    return runCatching {
        val ifaces = NetworkInterface.getNetworkInterfaces() ?: return null
        while (ifaces.hasMoreElements()) {
            val iface = ifaces.nextElement()
            if (!iface.isUp || iface.isLoopback) continue
            val addrs = iface.inetAddresses
            while (addrs.hasMoreElements()) {
                val addr = addrs.nextElement()
                if (addr is Inet4Address && !addr.isLoopbackAddress) {
                    return addr.hostAddress
                }
            }
        }
        null
    }.getOrNull()
}
