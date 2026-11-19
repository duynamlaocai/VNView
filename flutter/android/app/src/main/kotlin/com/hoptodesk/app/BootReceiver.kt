package com.hoptodesk.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import io.flutter.embedding.android.FlutterActivity

const val DEBUG_BOOT_COMPLETED = "com.hoptodesk.app.DEBUG_BOOT_COMPLETED"

class BootReceiver : BroadcastReceiver() {
    private val logTag = "tagBootReceiver"

    override fun onReceive(context: Context, intent: Intent) {
        Log.d(logTag, "onReceive ${intent.action}")

        if (Intent.ACTION_BOOT_COMPLETED == intent.action ||
            Intent.ACTION_MY_PACKAGE_REPLACED == intent.action ||
            DEBUG_BOOT_COMPLETED == intent.action
        ) {
            val prefs = context.getSharedPreferences(KEY_SHARED_PREFERENCES, FlutterActivity.MODE_PRIVATE)
            val startOnBoot = startOnBootEnabled(context)
            val dashboardLinked = prefs.getBoolean(KEY_DASHBOARD_LINKED, false) ||
                managedEnrollmentToken(context) != null
            if (!startOnBoot && !dashboardLinked) {
                Log.d(logTag, "neither start-on-boot nor dashboard-linked")
                return
            }

            if (dashboardLinked) {
                val ds = Intent(context, DashboardService::class.java).apply {
                    putExtra(EXT_INIT_FROM_BOOT, true)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(ds)
                } else {
                    context.startService(ds)
                }
            }

            if (startOnBoot) {
                startScreenSharingInBackground(context)
            }
        }
    }
}
