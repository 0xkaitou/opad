package org.omarchypad.shell

import androidx.compose.runtime.mutableStateListOf
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class ServiceLogStore(
    private val backingFile: File? = null,
    private val maxEntries: Int = 200,
) {
    val entries = mutableStateListOf<String>()

    init {
        backingFile?.takeIf { it.isFile }?.let { f ->
            runCatching {
                f.readLines().takeLast(maxEntries).forEach { entries.add(it) }
            }
        }
    }

    @Synchronized
    fun write(category: String, message: String) {
        val stamp = SimpleDateFormat("HH:mm:ss", Locale.US).format(Date())
        val line = "$stamp [$category] $message"
        entries.add(line)
        while (entries.size > maxEntries) {
            entries.removeAt(0)
        }
        backingFile?.let { f ->
            runCatching {
                f.parentFile?.mkdirs()
                f.writeText(entries.joinToString("\n") + "\n")
            }
        }
    }

    fun recent(limit: Int = 60): List<String> = entries.takeLast(limit)

    fun clear() {
        entries.clear()
        backingFile?.let { runCatching { it.writeText("") } }
    }
}
