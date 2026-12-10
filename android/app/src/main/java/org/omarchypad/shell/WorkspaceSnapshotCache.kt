package org.omarchypad.shell

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Handler
import android.os.Looper
import android.view.PixelCopy
import android.view.View
import android.view.Window
import androidx.compose.runtime.mutableStateMapOf

/**
 * Downscaled live thumbnail cache of occupied workspaces (`App/WorkspaceSnapshotCache.swift`).
 * Captures the active window via `PixelCopy` (with `View.draw` fallback) when leaving a workspace.
 */
class WorkspaceSnapshotCache {
    val snapshots = mutableStateMapOf<Int, Bitmap>()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun get(workspaceIndex: Int): Bitmap? = snapshots[workspaceIndex]

    fun put(workspaceIndex: Int, bitmap: Bitmap) {
        snapshots[workspaceIndex] = bitmap
    }

    fun captureFromWindow(workspaceIndex: Int, window: Window?, rootView: View?) {
        val view = rootView ?: return
        val w = view.width
        val h = view.height
        if (w <= 0 || h <= 0) return

        val thumbW = 360
        val thumbH = ((h.toFloat() / w.toFloat()) * thumbW).toInt().coerceIn(160, 320)

        if (window != null) {
            runCatching {
                val full = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                PixelCopy.request(
                    window,
                    full,
                    { result ->
                        if (result == PixelCopy.SUCCESS) {
                            val scaled = Bitmap.createScaledBitmap(full, thumbW, thumbH, true)
                            full.recycle()
                            snapshots[workspaceIndex] = scaled
                        } else {
                            full.recycle()
                            captureFallback(workspaceIndex, view, thumbW, thumbH)
                        }
                    },
                    mainHandler,
                )
                return
            }
        }
        captureFallback(workspaceIndex, view, thumbW, thumbH)
    }

    private fun captureFallback(workspaceIndex: Int, view: View, thumbW: Int, thumbH: Int) {
        runCatching {
            val bmp = Bitmap.createBitmap(thumbW, thumbH, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bmp)
            canvas.scale(thumbW.toFloat() / view.width.toFloat(), thumbH.toFloat() / view.height.toFloat())
            view.draw(canvas)
            snapshots[workspaceIndex] = bmp
        }
    }
}
