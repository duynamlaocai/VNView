package com.hoptodesk.app

import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.graphics.Point
import android.hardware.display.DisplayManager
import android.hardware.display.DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR
import android.hardware.display.DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC
import android.hardware.display.VirtualDisplay
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import android.view.WindowManager
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

object SystemCapture {

    private const val CAPTURE_VIDEO_OUTPUT_PERMISSION = "android.permission.CAPTURE_VIDEO_OUTPUT"
    private const val logTag = "system capture"
    private const val SCREENSHOT_TIMEOUT_MS = 3000L

    @Volatile
    private var refused = false

    fun isAvailable(context: Context): Boolean =
        !refused && context.checkSelfPermission(CAPTURE_VIDEO_OUTPUT_PERMISSION) ==
            PackageManager.PERMISSION_GRANTED

    fun markRefused() {
        refused = true
    }

    fun createMirror(
        context: Context, name: String, width: Int, height: Int, dpi: Int, surface: Surface
    ): VirtualDisplay? {
        val displayManager = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        return try {
            displayManager.createVirtualDisplay(
                name, width, height, dpi, surface,
                VIRTUAL_DISPLAY_FLAG_PUBLIC or VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR
            )
        } catch (e: SecurityException) {
            Log.w(logTag, "mirror display refused: $e")
            refused = true
            null
        }
    }

    fun screenshot(context: Context): Bitmap? {
        if (!isAvailable(context)) {
            return null
        }
        val size = Point()
        @Suppress("DEPRECATION")
        (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager).defaultDisplay.getRealSize(size)
        val width = size.x
        val height = size.y
        val reader = ImageReader.newInstance(width, height, PixelFormat.RGBA_8888, 2)
        val thread = HandlerThread("system screenshot").apply { start() }
        val latch = CountDownLatch(1)
        val shot = AtomicReference<Bitmap?>()
        reader.setOnImageAvailableListener({ source ->
            source.acquireLatestImage()?.use { image ->
                if (shot.get() == null) {
                    val plane = image.planes[0]
                    val padded = Bitmap.createBitmap(
                        plane.rowStride / plane.pixelStride, height, Bitmap.Config.ARGB_8888
                    )
                    padded.copyPixelsFromBuffer(plane.buffer)
                    shot.set(if (padded.width == width) padded else Bitmap.createBitmap(padded, 0, 0, width, height).also { padded.recycle() })
                    latch.countDown()
                }
            }
        }, Handler(thread.looper))
        val display = createMirror(
            context, "HopToDeskShot", width, height,
            context.resources.displayMetrics.densityDpi, reader.surface
        )
        if (display != null) {
            latch.await(SCREENSHOT_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            display.release()
        }
        reader.setOnImageAvailableListener(null, null)
        thread.quitSafely()
        thread.join()
        reader.close()
        return shot.get()
    }
}
