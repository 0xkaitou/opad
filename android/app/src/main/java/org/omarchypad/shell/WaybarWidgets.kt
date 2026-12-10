package org.omarchypad.shell

data class WaybarCustomWidget(
    val id: String,
    val text: String,
    val tooltip: String = "",
    val cssClass: String = "",
)

object WaybarWidgetParser {
    private fun extractString(json: String, key: String): String? {
        val m = Regex("\"" + Regex.escape(key) + "\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\"").find(json) ?: return null
        return m.groupValues[1].replace("\\\"", "\"").replace("\\\\", "\\")
    }

    fun parseJsonLine(id: String, raw: String): WaybarCustomWidget? {
        val t = raw.trim()
        if (t.isEmpty()) return null
        if (t.startsWith("{") && t.endsWith("}")) {
            val text = extractString(t, "text") ?: return null
            return WaybarCustomWidget(
                id = id,
                text = text,
                tooltip = extractString(t, "tooltip").orEmpty(),
                cssClass = extractString(t, "class").orEmpty(),
            )
        }
        return WaybarCustomWidget(id = id, text = t.take(48))
    }
}
