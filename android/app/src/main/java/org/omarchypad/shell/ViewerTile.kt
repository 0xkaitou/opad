package org.omarchypad.shell

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import uniffi.opad_core.WmTilePlacement
import java.io.File

@Composable
fun ViewerTile(
    placement: WmTilePlacement,
    shell: ShellState,
    theme: LoadedTheme,
) {
    val context = LocalContext.current
    val sourcePath = placement.address.orEmpty()
    val lower = sourcePath.lowercase()
    val isImage = lower.endsWith(".png") || lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".webp")
    val isPdf = lower.endsWith(".pdf")

    var pdfPageIdx by remember(sourcePath) { mutableIntStateOf(0) }
    var pdfPageCount by remember(sourcePath) { mutableIntStateOf(0) }
    var pdfBitmap by remember(sourcePath, pdfPageIdx) { mutableStateOf<Bitmap?>(null) }

    val imageBitmap = remember(sourcePath) {
        when {
            !isImage -> null
            sourcePath.startsWith("asset:") -> runCatching {
                context.assets.open(sourcePath.removePrefix("asset:")).use { BitmapFactory.decodeStream(it) }
            }.getOrNull()
            else -> runCatching {
                val f = File(sourcePath)
                if (f.isFile) BitmapFactory.decodeFile(f.absolutePath) else null
            }.getOrNull()
        }
    }

    val textContent = remember(sourcePath) {
        if (isImage || isPdf) null
        else runCatching {
            val f = File(sourcePath)
            if (f.isFile) f.readText().take(32_000) else "File not found: $sourcePath"
        }.getOrElse { "Unable to read: ${it.message}" }
    }

    if (isPdf) {
        DisposableEffect(sourcePath, pdfPageIdx) {
            val f = File(sourcePath)
            var pfd: ParcelFileDescriptor? = null
            var renderer: PdfRenderer? = null
            if (f.isFile) {
                runCatching {
                    pfd = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY)
                    renderer = PdfRenderer(pfd!!)
                    pdfPageCount = renderer!!.pageCount
                    if (pdfPageCount > 0) {
                        val clamped = pdfPageIdx.coerceIn(0, pdfPageCount - 1)
                        renderer!!.openPage(clamped).use { page ->
                            val bmp = Bitmap.createBitmap(page.width * 2, page.height * 2, Bitmap.Config.ARGB_8888)
                            bmp.eraseColor(android.graphics.Color.WHITE)
                            page.render(bmp, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            pdfBitmap = bmp
                        }
                    }
                }
            }
            onDispose {
                runCatching { renderer?.close() }
                runCatching { pfd?.close() }
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(theme.bg)
            .testTag("viewer-tile"),
    ) {
        // Sharp Omarchy Viewer header bar
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween,
            modifier = Modifier
                .fillMaxWidth()
                .height(34.dp)
                .background(theme.surface)
                .border(1.dp, theme.fg.copy(alpha = 0.14f))
                .padding(horizontal = 10.dp),
        ) {
            Text(
                text = "Viewer · ${File(sourcePath.removePrefix("asset:")).name.ifBlank { placement.title }}",
                color = theme.fg,
                fontFamily = shell.fontFamily,
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f),
            )
            if (isPdf && pdfPageCount > 1) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        text = "‹",
                        color = theme.accent,
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.clickable { if (pdfPageIdx > 0) pdfPageIdx -= 1 },
                    )
                    Text(
                        text = "${pdfPageIdx + 1}/$pdfPageCount",
                        color = theme.fgMuted,
                        fontFamily = shell.fontFamily,
                        fontSize = 10.sp,
                    )
                    Text(
                        text = "›",
                        color = theme.accent,
                        fontFamily = shell.fontFamily,
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Bold,
                        modifier = Modifier.clickable { if (pdfPageIdx + 1 < pdfPageCount) pdfPageIdx += 1 },
                    )
                }
            } else if (imageBitmap != null) {
                Text(
                    text = "${imageBitmap.width}×${imageBitmap.height}",
                    color = theme.fgMuted,
                    fontFamily = shell.fontFamily,
                    fontSize = 10.sp,
                )
            }
        }

        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(12.dp),
        ) {
            when {
                imageBitmap != null -> {
                    Image(
                        bitmap = imageBitmap.asImageBitmap(),
                        contentDescription = placement.title,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize().border(1.dp, theme.fg.copy(alpha = 0.2f)),
                    )
                }
                pdfBitmap != null -> {
                    Image(
                        bitmap = pdfBitmap!!.asImageBitmap(),
                        contentDescription = placement.title,
                        contentScale = ContentScale.Fit,
                        modifier = Modifier.fillMaxSize(),
                    )
                }
                else -> {
                    Text(
                        text = textContent.orEmpty(),
                        color = theme.fg,
                        fontFamily = shell.fontFamily,
                        fontSize = 12.sp,
                        modifier = Modifier
                            .fillMaxSize()
                            .verticalScroll(rememberScrollState()),
                    )
                }
            }
        }
    }
}
