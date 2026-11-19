package com.hoptodesk.app

import android.content.Context
import android.content.pm.PackageManager
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.FrameLayout

private val tvFeatures = listOf(
    PackageManager.FEATURE_LEANBACK,
    "android.software.leanback_only",
    "android.hardware.type.television",
    "amazon.hardware.fire_tv",
)

private val remoteNavigationKeys = setOf(
    KeyEvent.KEYCODE_DPAD_UP,
    KeyEvent.KEYCODE_DPAD_DOWN,
    KeyEvent.KEYCODE_DPAD_LEFT,
    KeyEvent.KEYCODE_DPAD_RIGHT,
    KeyEvent.KEYCODE_DPAD_CENTER,
)

fun isTelevision(context: Context): Boolean =
    tvFeatures.any { context.packageManager.hasSystemFeature(it) }

class TvKeyFrame(context: Context, private val content: View) : FrameLayout(context) {
    private val inputMethodManager =
        context.getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
    var keyboardHeld = true

    init {
        addView(content, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    override fun dispatchKeyEventPreIme(event: KeyEvent): Boolean {
        if (event.keyCode in remoteNavigationKeys &&
            (keyboardHeld || inputMethodManager?.isAcceptingText != true)
        ) {
            return content.dispatchKeyEvent(event)
        }
        return super.dispatchKeyEventPreIme(event)
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        if (hasWindowFocus && !content.hasFocus()) content.requestFocus()
    }

    fun dispatchRemoteKeyWithoutFocus(event: KeyEvent): Boolean {
        if (event.keyCode !in remoteNavigationKeys || content.hasFocus()) return false
        content.requestFocus()
        return content.dispatchKeyEvent(event)
    }
}
