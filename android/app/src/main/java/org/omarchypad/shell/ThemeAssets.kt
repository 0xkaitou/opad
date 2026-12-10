package org.omarchypad.shell

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Typeface
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import uniffi.opad_core.ThemePalette
import uniffi.opad_core.ThemeSummary
import uniffi.opad_core.parseThemePalette
import uniffi.opad_core.parseThemeSummary
import uniffi.opad_core.sortThemeCatalog
import java.io.File

data class LoadedTheme(
    val id: String,
    val slug: String,
    val name: String,
    val palette: ThemePalette,
    val isUserInstalled: Boolean,
) {
    val bg: Color get() = rgbColor(palette.bg)
    val surface: Color get() = rgbColor(palette.surface)
    val fg: Color get() = rgbColor(palette.fg)
    val fgMuted: Color get() = rgbColor(palette.fgMuted)
    val accent: Color get() = rgbColor(palette.accent)
    val muted: Color get() = rgbColor(palette.muted)
    val selectionBg: Color get() = rgbColor(palette.selectionBg)
    val ok: Color get() = ansiColor(2)
    val warn: Color get() = ansiColor(3)
    val err: Color get() = ansiColor(1)

    fun ansiColor(index: Int): Color {
        val raw = palette.ansi.getOrElse(index) { palette.fg }
        return rgbColor(raw)
    }
}

fun rgbColor(rgb: UInt, alpha: Float = 1f): Color {
    val v = rgb.toInt()
    val r = ((v shr 16) and 0xFF) / 255f
    val g = ((v shr 8) and 0xFF) / 255f
    val b = (v and 0xFF) / 255f
    return Color(r, g, b, alpha)
}

class ThemeAssetLoader(private val context: Context) {
    private val wallpaperCache = LinkedHashMap<String, Bitmap?>()
    private val appIconCache = LinkedHashMap<String, ImageBitmap?>()
    private val repoResourcesDir: File? by lazy {
        System.getProperty("opad.repo.root")
            ?.takeIf { it.isNotBlank() }
            ?.let { File(it, "Resources") }
            ?.takeIf { it.isDirectory }
    }

    private fun listAssetEntries(dir: String): List<String> {
        val fromAssets = runCatching { context.assets.list(dir).orEmpty().toList() }.getOrDefault(emptyList())
        if (fromAssets.isNotEmpty()) {
            return fromAssets.map { it.substringBefore("/") }.distinct().sorted()
        }
        return repoResourcesDir?.let { File(it, dir).list()?.sorted() } ?: emptyList()
    }

    private fun openAssetStream(path: String): java.io.InputStream? {
        runCatching { context.assets.open(path) }.getOrNull()?.let { return it }
        val file = repoResourcesDir?.let { File(it, path) }?.takeIf { it.isFile } ?: return null
        return runCatching { file.inputStream() }.getOrNull()
    }

    val nerdTypeface: Typeface by lazy {
        runCatching {
            Typeface.createFromAsset(context.assets, "Fonts/JetBrainsMonoNerdFont-Regular.ttf")
        }.getOrElse {
            val f = repoResourcesDir?.let { File(it, "Fonts/JetBrainsMonoNerdFont-Regular.ttf") }
            if (f != null && f.isFile) runCatching { Typeface.createFromFile(f) }.getOrElse { Typeface.MONOSPACE }
            else Typeface.MONOSPACE
        }
    }

    fun loadAppIcon(name: String): ImageBitmap? {
        if (appIconCache.containsKey(name)) return appIconCache[name]
        val loaded = runCatching {
            openAssetStream("AppIcons/$name.png")?.use { stream ->
                BitmapFactory.decodeStream(stream)?.asImageBitmap()
            }
        }.getOrNull()
        appIconCache[name] = loaded
        return loaded
    }

    val nerdFontFamily: FontFamily by lazy {
        runCatching {
            val regular = repoResourcesDir?.let { File(it, "Fonts/JetBrainsMonoNerdFont-Regular.ttf") }
            if (context.assets.list("Fonts").orEmpty().isEmpty() && regular != null && regular.isFile) {
                FontFamily(
                    Font(regular, FontWeight.Normal),
                    Font(File(repoResourcesDir, "Fonts/JetBrainsMonoNerdFont-SemiBold.ttf"), FontWeight.SemiBold),
                    Font(File(repoResourcesDir, "Fonts/JetBrainsMonoNerdFont-Bold.ttf"), FontWeight.Bold),
                )
            } else {
                FontFamily(
                    Font("Fonts/JetBrainsMonoNerdFont-Regular.ttf", context.assets, FontWeight.Normal),
                    Font("Fonts/JetBrainsMonoNerdFont-SemiBold.ttf", context.assets, FontWeight.SemiBold),
                    Font("Fonts/JetBrainsMonoNerdFont-Bold.ttf", context.assets, FontWeight.Bold),
                )
            }
        }.getOrElse { FontFamily.Monospace }
    }

    fun loadAllThemes(): List<LoadedTheme> {
        val loaded = mutableListOf<LoadedTheme>()
        val summaries = mutableListOf<ThemeSummary>()
        val bySlug = mutableMapOf<String, LoadedTheme>()

        // 1. All 24 stock Omarchy 4.6 themes from shared Resources/Themes/
        val stockSlugs = listAssetEntries("Themes")
        for (slug in stockSlugs) {
            val raw = runCatching {
                openAssetStream("Themes/$slug/colors.toml")?.bufferedReader()?.use { it.readText() }
            }.getOrNull() ?: continue
            val palette = runCatching { parseThemePalette(raw) }.getOrNull() ?: continue
            val summary = runCatching { parseThemeSummary(slug, raw) }.getOrNull() ?: continue
            summaries += summary
            bySlug["builtin:$slug"] = LoadedTheme(
                id = "builtin:$slug",
                slug = slug,
                name = summary.name,
                palette = palette,
                isUserInstalled = false,
            )
        }
        val sortedStock = sortThemeCatalog(summaries)
        for (s in sortedStock) {
            bySlug["builtin:${s.slug}"]?.let { loaded += it }
        }

        // 2. User / Plugin Store installed themes from filesDir/Themes/<slug>/colors.toml
        val userThemesDir = File(context.filesDir, "Themes")
        val userDirs = userThemesDir.listFiles()?.filter { it.isDirectory }?.sortedBy { it.name }.orEmpty()
        for (dir in userDirs) {
            val colorsFile = File(dir, "colors.toml")
            if (!colorsFile.isFile) continue
            val raw = runCatching { colorsFile.readText() }.getOrNull() ?: continue
            val palette = runCatching { parseThemePalette(raw) }.getOrNull() ?: continue
            val summary = runCatching { parseThemeSummary(dir.name, raw) }.getOrNull() ?: continue
            loaded += LoadedTheme(
                id = "user:${dir.name}",
                slug = dir.name,
                name = summary.name,
                palette = palette,
                isUserInstalled = true,
            )
        }

        return loaded
    }

    fun listWallpapers(slug: String): List<String> =
        listAssetEntries("Wallpapers/$slug")
            .filter {
                val lower = it.lowercase()
                lower.endsWith(".jpg") || lower.endsWith(".jpeg") || lower.endsWith(".png") || lower.endsWith(".webp")
            }
            .sorted()

    fun loadWallpaper(slug: String, index: Int = 0): Bitmap? {
        val candidates = listWallpapers(slug)
        val chosen = if (candidates.isEmpty()) null else candidates[Math.floorMod(index, candidates.size)]
        val cacheKey = if (chosen != null) "$slug/$chosen" else slug
        if (wallpaperCache.containsKey(cacheKey)) return wallpaperCache[cacheKey]
        val bmp = if (chosen != null) {
            runCatching {
                val opts = BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.RGB_565 }
                openAssetStream("Wallpapers/$slug/$chosen")?.use { stream ->
                    BitmapFactory.decodeStream(stream, null, opts)
                }
            }.getOrNull()
        } else null

        if (wallpaperCache.size >= 12) {
            val firstKey = wallpaperCache.keys.firstOrNull()
            if (firstKey != null) wallpaperCache.remove(firstKey)
        }
        wallpaperCache[cacheKey] = bmp
        return bmp
    }

    fun loadBundledPluginCatalogJson(): String? {
        return runCatching {
            openAssetStream("Catalog/plugins.json")?.bufferedReader()?.use { it.readText() }
        }.getOrNull()
    }
}
