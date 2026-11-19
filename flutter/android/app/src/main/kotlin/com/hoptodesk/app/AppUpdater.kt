package com.hoptodesk.app

import android.app.Activity
import android.app.PendingIntent
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import com.google.android.play.core.appupdate.AppUpdateManagerFactory
import com.google.android.play.core.appupdate.AppUpdateOptions
import com.google.android.play.core.install.model.AppUpdateType
import com.google.android.play.core.install.model.UpdateAvailability
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.UUID
import kotlin.concurrent.thread

object AppUpdater {
    private const val logTag = "AppUpdater"
    private const val siteManifestUrl = "https://dl.hoptodesk.com/latest.json"
    private const val siteHost = "dl.hoptodesk.com"
    private const val siteApkName = "hoptodesk.apk"
    private const val siteVersionCodeOffset = 2_000_000L
    private const val playStorePackage = "com.android.vending"
    private const val timeoutMs = 15_000
    private const val confirmInstallAction = "android.content.pm.action.CONFIRM_INSTALL"
    private val statusAction = "com.hoptodesk.app.UPDATE_STATUS." + UUID.randomUUID()

    private data class SiteRelease(
        val version: String,
        val build: Long?,
        val url: String,
        val size: Long,
        val sha256: String,
    )

    private val main = Handler(Looper.getMainLooper())

    @Volatile
    private var pending: SiteRelease? = null

    @Volatile
    private var downloading = false

    private var receiverRegistered = false

    fun check(activity: Activity, fromSite: Boolean, result: MethodChannel.Result) {
        if (fromSite && !installedByPlay(activity)) {
            checkSite(activity, result)
        } else {
            checkPlay(activity, result)
        }
    }

    fun install(activity: Activity, result: MethodChannel.Result) {
        val release = pending
        if (release == null || downloading) {
            result.success("failed")
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            openUrl(activity, release.url)
            result.success("browser")
            return
        }
        if (!activity.packageManager.canRequestPackageInstalls()) {
            openInstallPermission(activity)
            result.success("permission")
            return
        }
        downloading = true
        val ctx = activity.applicationContext
        result.success("downloading")
        thread {
            val committed = try {
                val file = download(ctx, release)
                if (file != null) {
                    commit(ctx, file)
                    true
                } else {
                    false
                }
            } catch (e: Exception) {
                Log.w(logTag, "update install failed: $e")
                false
            }
            downloading = false
            sendDone(if (committed) "installing" else "failed")
        }
    }

    private fun checkPlay(activity: Activity, result: MethodChannel.Result) {
        val manager = try {
            AppUpdateManagerFactory.create(activity)
        } catch (e: Exception) {
            null
        }
        if (manager == null) {
            openPlayListing(activity)
            result.success(mapOf("status" to "store"))
            return
        }
        manager.appUpdateInfo
            .addOnSuccessListener { info ->
                val availability = info.updateAvailability()
                val canUpdate = availability == UpdateAvailability.UPDATE_AVAILABLE &&
                    info.isUpdateTypeAllowed(AppUpdateType.IMMEDIATE)
                val resumes = availability == UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS
                when {
                    canUpdate || resumes -> {
                        @Suppress("DEPRECATION")
                        manager.startUpdateFlow(
                            info,
                            activity,
                            AppUpdateOptions.newBuilder(AppUpdateType.IMMEDIATE).build()
                        ).addOnFailureListener { openPlayListing(activity) }
                        result.success(mapOf("status" to "started"))
                    }
                    availability == UpdateAvailability.UPDATE_NOT_AVAILABLE ->
                        result.success(mapOf("status" to "latest"))
                    else -> {
                        openPlayListing(activity)
                        result.success(mapOf("status" to "store"))
                    }
                }
            }
            .addOnFailureListener {
                openPlayListing(activity)
                result.success(mapOf("status" to "store"))
            }
    }

    private fun checkSite(activity: Activity, result: MethodChannel.Result) {
        val ctx = activity.applicationContext
        thread {
            val reply: Map<String, String> = try {
                val release = fetchSiteRelease()
                when {
                    release == null -> mapOf("status" to "failed")
                    isNewer(ctx, release) -> {
                        pending = release
                        mapOf("status" to "available", "version" to release.version)
                    }
                    else -> mapOf("status" to "latest")
                }
            } catch (e: Exception) {
                Log.w(logTag, "update check failed: $e")
                mapOf("status" to "failed")
            }
            main.post { result.success(reply) }
        }
    }

    private fun fetchSiteRelease(): SiteRelease? {
        val conn = URL(siteManifestUrl).openConnection() as HttpURLConnection
        conn.connectTimeout = timeoutMs
        conn.readTimeout = timeoutMs
        try {
            if (conn.responseCode != HttpURLConnection.HTTP_OK) return null
            val text = conn.inputStream.bufferedReader().use { it.readText() }
            val entry = JSONObject(text).optJSONObject("files")?.optJSONObject(siteApkName) ?: return null
            val url = entry.optString("url")
            val sha256 = entry.optString("sha256").lowercase()
            val size = entry.optLong("size", -1)
            val version = entry.optString("version")
            val build = entry.optLong("build", -1).takeIf { it > 0 }
            val parsed = Uri.parse(url)
            if (parsed.scheme != "https" || parsed.host != siteHost) return null
            if (sha256.length != 64 || size <= 0 || version.isEmpty()) return null
            return SiteRelease(version, build, url, size, sha256)
        } finally {
            conn.disconnect()
        }
    }

    private fun isNewer(ctx: Context, release: SiteRelease): Boolean {
        val info = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
        val build = release.build
        if (build != null) {
            val installedCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            return build + siteVersionCodeOffset > installedCode
        }
        return compareVersions(release.version, info.versionName ?: "") > 0
    }

    private fun compareVersions(a: String, b: String): Int {
        val left = a.split('.').map { it.toIntOrNull() ?: 0 }
        val right = b.split('.').map { it.toIntOrNull() ?: 0 }
        for (i in 0 until maxOf(left.size, right.size)) {
            val diff = left.getOrElse(i) { 0 } - right.getOrElse(i) { 0 }
            if (diff != 0) return diff
        }
        return 0
    }

    private fun download(ctx: Context, release: SiteRelease): File? {
        val file = File(ctx.cacheDir, siteApkName)
        file.delete()
        val conn = URL(release.url).openConnection() as HttpURLConnection
        conn.connectTimeout = timeoutMs
        conn.readTimeout = timeoutMs
        var verified = false
        try {
            if (conn.responseCode != HttpURLConnection.HTTP_OK) return null
            val digest = MessageDigest.getInstance("SHA-256")
            var received = 0L
            var lastPercent = -1
            conn.inputStream.use { input ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (received <= release.size) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                        digest.update(buffer, 0, count)
                        received += count
                        val percent = (minOf(received, release.size) * 100 / release.size).toInt()
                        if (percent != lastPercent) {
                            lastPercent = percent
                            main.post { MainActivity.flutterMethodChannel?.invokeMethod("update_progress", percent) }
                        }
                    }
                }
            }
            val hex = digest.digest().joinToString("") { "%02x".format(it) }
            verified = received == release.size && hex == release.sha256
            if (!verified) Log.w(logTag, "update file did not match: $received bytes")
            return if (verified) file else null
        } finally {
            conn.disconnect()
            if (!verified) file.delete()
        }
    }

    private fun commit(ctx: Context, file: File) {
        registerStatusReceiver(ctx)
        val installer = ctx.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(ctx.packageName)
        val sessionId = installer.createSession(params)
        try {
            installer.openSession(sessionId).use { session ->
                file.inputStream().use { input ->
                    session.openWrite(siteApkName, 0, file.length()).use { output ->
                        input.copyTo(output)
                        session.fsync(output)
                    }
                }
                val intent = Intent(statusAction).setPackage(ctx.packageName)
                val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                session.commit(PendingIntent.getBroadcast(ctx, sessionId, intent, flags).intentSender)
            }
        } catch (e: Exception) {
            installer.abandonSession(sessionId)
            throw e
        } finally {
            file.delete()
        }
    }

    private val statusReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    val confirm: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(Intent.EXTRA_INTENT)
                    }
                    try {
                        if (confirm == null || !leavesThisApp(context, confirm)) {
                            sendDone("failed")
                        } else {
                            context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        }
                    } catch (e: Exception) {
                        Log.w(logTag, "could not open the installer: $e")
                        sendDone("failed")
                    }
                }
                PackageInstaller.STATUS_SUCCESS, PackageInstaller.STATUS_FAILURE_ABORTED -> {}
                else -> {
                    Log.w(logTag, "install status: ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
                    sendDone("failed")
                }
            }
        }
    }

    private fun leavesThisApp(ctx: Context, intent: Intent): Boolean {
        val grants = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        if (intent.flags and grants != 0) return false
        val target = intent.component?.packageName ?: intent.`package`
            ?: return intent.action == confirmInstallAction
        return target != ctx.packageName
    }

    private fun registerStatusReceiver(ctx: Context) {
        if (receiverRegistered) return
        val filter = IntentFilter(statusAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ctx.registerReceiver(statusReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            ctx.registerReceiver(statusReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun sendDone(status: String) {
        main.post { MainActivity.flutterMethodChannel?.invokeMethod("update_done", status) }
    }

    private fun installedByPlay(ctx: Context): Boolean = try {
        val installer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            ctx.packageManager.getInstallSourceInfo(ctx.packageName).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            ctx.packageManager.getInstallerPackageName(ctx.packageName)
        }
        installer == playStorePackage
    } catch (e: Exception) {
        false
    }

    private fun openPlayListing(activity: Activity) {
        val id = activity.packageName
        try {
            activity.startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse("market://details?id=$id")).setPackage(playStorePackage)
            )
        } catch (e: ActivityNotFoundException) {
            openUrl(activity, "https://play.google.com/store/apps/details?id=$id")
        }
    }

    private fun openInstallPermission(activity: Activity) {
        try {
            activity.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${activity.packageName}"))
            )
        } catch (e: ActivityNotFoundException) {
            Log.w(logTag, "no install permission screen on this device")
        }
    }

    private fun openUrl(activity: Activity, url: String) {
        try {
            activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)))
        } catch (e: ActivityNotFoundException) {
            Log.w(logTag, "no app opens $url")
        }
    }
}
