package com.yash.phone_link

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.AudioManager
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.yash.media_link.MediaLinkPlugin
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Small native bridge used by the Setup screen:
 *  - open Xiaomi / Android settings screens (with fallbacks)
 *  - read and max out the alarm volume (the alarm plays on the alarm stream)
 *  - ask for the phone permissions used by call alerts
 *  - ask for the photos/videos permission used by photo sync
 */
class MainActivity : FlutterActivity() {

    private var pendingPermResult: MethodChannel.Result? = null

    private val callPermissions: Array<String>
        get() = buildList {
            add(Manifest.permission.READ_PHONE_STATE)
            add(Manifest.permission.READ_CALL_LOG)
            add(Manifest.permission.READ_CONTACTS)
            add(Manifest.permission.SEND_SMS)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                add(Manifest.permission.ANSWER_PHONE_CALLS)
            }
        }.toTypedArray()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "phone_link/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openSetting" -> {
                        val key = call.argument<String>("key") ?: ""
                        result.success(openSetting(key))
                    }
                    "alarmVolume" -> {
                        val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                        result.success(
                            mapOf(
                                "current" to am.getStreamVolume(AudioManager.STREAM_ALARM),
                                "max" to am.getStreamMaxVolume(AudioManager.STREAM_ALARM),
                            )
                        )
                    }
                    "setAlarmVolumeMax" -> {
                        try {
                            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
                            val max = am.getStreamMaxVolume(AudioManager.STREAM_ALARM)
                            am.setStreamVolume(AudioManager.STREAM_ALARM, max, 0)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "requestCallPermissions" ->
                        askPermissions(callPermissions.toList(), result)
                    "requestMediaPermissions" ->
                        askPermissions(MediaLinkPlugin.readPermissions(), result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun askPermissions(perms: List<String>, result: MethodChannel.Result) {
        val missing = perms.filter {
            checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(true)
        } else if (pendingPermResult != null) {
            result.success(false)
        } else {
            pendingPermResult = result
            requestPermissions(missing.toTypedArray(), PERM_REQUEST)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != PERM_REQUEST) return
        val r = pendingPermResult ?: return
        pendingPermResult = null
        r.success(grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED })
    }

    companion object {
        private const val PERM_REQUEST = 4101
    }

    private fun tryStart(intent: Intent): Boolean {
        return try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun appDetails(): Intent =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))

    private fun openSetting(key: String): Boolean {
        val candidates: List<Intent> = when (key) {
            "autostart" -> listOf(
                Intent().setComponent(
                    ComponentName(
                        "com.miui.securitycenter",
                        "com.miui.permcenter.autostart.AutoStartManagementActivity"
                    )
                )
            )
            "battery" -> listOf(
                Intent().setComponent(
                    ComponentName(
                        "com.miui.powerkeeper",
                        "com.miui.powerkeeper.ui.HiddenAppsConfigActivity"
                    )
                )
                    .putExtra("package_name", packageName)
                    .putExtra("package_label", "Phone Link")
            )
            "otherPerms" -> listOf(
                Intent("miui.intent.action.APP_PERM_EDITOR")
                    .setClassName(
                        "com.miui.securitycenter",
                        "com.miui.permcenter.permissions.PermissionsEditorActivity"
                    )
                    .putExtra("extra_pkgname", packageName),
                Intent("miui.intent.action.APP_PERM_EDITOR")
                    .putExtra("extra_pkgname", packageName)
            )
            "notifications" -> listOf(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
            )
            "hotspot" -> listOf(
                Intent().setClassName("com.android.settings", "com.android.settings.TetherSettings"),
                Intent(Settings.ACTION_WIRELESS_SETTINGS)
            )
            "wifi" -> listOf(Intent(Settings.ACTION_WIFI_SETTINGS))
            else -> emptyList()
        }
        for (intent in candidates) {
            if (tryStart(intent)) return true
        }
        return tryStart(appDetails())
    }
}
