package org.omarchypad.shell

import android.graphics.Bitmap
import android.os.Build
import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Exact 1:1 port of iPad `LockScreenView` (`App/LockScreenView.swift`, `Core/LockScreenModel.swift`):
 * Blurred wallpaper (`48 dp`, scale `1.12`) + `theme.bg @ 0.35`, top bold monospaced clock + date,
 * centered `381 x 67 dp` sharp `0 dp` input field (`3 dp` active/err border), optional sharp 3x4 PIN pad,
 * and `250 ms` 5-keyframe horizontal shake (`[-14, 12, -8, 4, 0]`) via Rust `ui_motion_spec`.
 */
@Composable
fun LockScreenOverlay(
    shell: ShellState,
    theme: LoadedTheme,
    wallpaper: Bitmap?,
    modifier: Modifier = Modifier,
) {
    val motion = rememberStockMotion(shell.animationsEnabled)
    var enteredPin by remember { mutableStateOf("") }
    var failed by remember { mutableStateOf(false) }
    var shakeTrigger by remember { mutableIntStateOf(0) }
    val shakeOffset = remember { Animatable(0f) }

    var timeText by remember { mutableStateOf(formatLockTime()) }
    var dateText by remember { mutableStateOf(formatLockDate()) }

    LaunchedEffect(Unit) {
        while (true) {
            timeText = formatLockTime()
            dateText = formatLockDate()
            delay(15_000)
        }
    }

    LaunchedEffect(shakeTrigger) {
        if (shakeTrigger > 0) {
            shakeOffset.snapTo(0f)
            if (!motion.reduceMotion) {
                shakeOffset.animateTo(0f, animationSpec = StockMotionCompose.lockShake(motion))
            }
        }
    }

    val expectedPin = shell.lockPin
    val requiresPin = !expectedPin.isNullOrEmpty()

    val context = LocalContext.current
    fun triggerBiometricUnlock() {
        val activity = context as? FragmentActivity ?: return
        val bm = BiometricManager.from(context)
        val canAuth = bm.canAuthenticate(
            BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL,
        )
        if (canAuth != BiometricManager.BIOMETRIC_SUCCESS) {
            shell.postNotification("Biometrics", "No enrolled fingerprint or PIN on device", OPadGlyphs.bar.lock)
            return
        }
        val executor = ContextCompat.getMainExecutor(context)
        val prompt = BiometricPrompt(
            activity,
            executor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                    shell.unlockScreen()
                }
            },
        )
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle("Unlock OPad")
            .setSubtitle("Authenticate to unlock desktop")
            .setAllowedAuthenticators(
                BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL,
            )
            .build()
        prompt.authenticate(info)
    }

    fun submitAttempt() {
        if (!requiresPin) {
            shell.unlockScreen()
            return
        }
        if (enteredPin == expectedPin) {
            enteredPin = ""
            failed = false
            shell.unlockScreen()
        } else {
            enteredPin = ""
            failed = true
            shakeTrigger += 1
        }
    }

    Box(
        modifier = modifier
            .fillMaxSize()
            .background(theme.bg)
            .testTag("lock-screen-overlay")
            .clickable(
                interactionSource = remember { MutableInteractionSource() },
                indication = null,
            ) {
                if (!requiresPin) shell.unlockScreen()
            },
    ) {
        if (wallpaper != null) {
            val blurMod = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                Modifier.blur(48.dp)
            } else {
                Modifier
            }
            Image(
                bitmap = wallpaper.asImageBitmap(),
                contentDescription = null,
                contentScale = ContentScale.Crop,
                modifier = Modifier
                    .fillMaxSize()
                    .graphicsLayer(scaleX = 1.12f, scaleY = 1.12f)
                    .then(blurMod),
            )
        }
        Box(
            modifier = Modifier
                .fillMaxSize()
                .background(theme.bg.copy(alpha = 0.35f)),
        )

        // Hyprlock clock: bold time over date, high above the centered field
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(6.dp),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .padding(top = if (requiresPin) 44.dp else 88.dp)
                .testTag("lock-clock"),
        ) {
            Text(
                text = timeText,
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = if (requiresPin) 52.sp else 68.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                text = dateText,
                color = theme.fg.copy(alpha = 0.80f),
                fontFamily = shell.fontFamily,
                fontSize = 16.sp,
            )
        }

        // Centered 381 x 67 dp field + optional sharp 0 dp PIN keypad
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(20.dp),
            modifier = Modifier.align(Alignment.Center).padding(top = if (requiresPin) 64.dp else 20.dp),
        ) {
            val borderColor = if (failed) theme.err else theme.accent
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .offset(x = shakeOffset.value.dp)
                    .width(381.dp)
                    .height(67.dp)
                    .background(theme.bg)
                    .border(3.dp, borderColor)
                    .testTag("lock-field")
                    .clickable { submitAttempt() },
            ) {
                if (enteredPin.isEmpty()) {
                    Text(
                        text = when {
                            failed -> "Incorrect PIN"
                            requiresPin -> "Enter PIN"
                            else -> "Tap to unlock"
                        },
                        color = if (failed) theme.err else theme.fg.copy(alpha = 0.66f),
                        fontFamily = shell.fontFamily,
                        fontSize = 18.sp,
                    )
                } else {
                    Text(
                        text = "●".repeat(enteredPin.length),
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 21.sp,
                        letterSpacing = 3.sp,
                        maxLines = 1,
                    )
                }
            }

            if (requiresPin) {
                val rows = listOf(
                    listOf("1", "2", "3"),
                    listOf("4", "5", "6"),
                    listOf("7", "8", "9"),
                    listOf("DEL", "0", "OK"),
                )
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (row in rows) {
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            for (key in row) {
                                Box(
                                    contentAlignment = Alignment.Center,
                                    modifier = Modifier
                                        .size(64.dp)
                                        .background(theme.bg)
                                        .border(1.dp, theme.fg.copy(alpha = 0.28f))
                                        .clickable {
                                            failed = false
                                            when (key) {
                                                "DEL" -> if (enteredPin.isNotEmpty()) enteredPin = enteredPin.dropLast(1)
                                                "OK" -> submitAttempt()
                                                else -> {
                                                    enteredPin += key
                                                    if (expectedPin != null && enteredPin.length >= expectedPin.length) {
                                                        submitAttempt()
                                                    }
                                                }
                                            }
                                        },
                                ) {
                                    Text(
                                        text = when (key) {
                                            "DEL" -> "⌫"
                                            "OK" -> "↵"
                                            else -> key
                                        },
                                        color = theme.fg,
                                        fontFamily = shell.fontFamily,
                                        fontSize = 20.sp,
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun formatLockTime(): String =
    SimpleDateFormat("HH:mm", Locale.US).format(Date())

private fun formatLockDate(): String =
    SimpleDateFormat("EEEE, MMMM d", Locale.US).format(Date())
