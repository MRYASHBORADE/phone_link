package com.yash.media_link

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Registered in every Flutter engine, including the background service's,
 * so photo sync works without the UI being open.
 *
 * Methods (phone_link/media):
 *  - storageRoot: "/storage/emulated/0" (shared storage)
 *  - canReadMedia: photos + videos read permission granted
 *  - scanFile {path, mime}: add a received file to the gallery
 *
 * Asking for the permission needs an Activity, so that lives in MainActivity.
 */
class MediaLinkPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var context: Context
    private var methods: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "phone_link/media").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods?.setMethodCallHandler(null)
        methods = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "storageRoot" -> {
                @Suppress("DEPRECATION")
                result.success(Environment.getExternalStorageDirectory().absolutePath)
            }
            "canReadMedia" -> result.success(readPermissions().all {
                context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
            })
            "scanFile" -> {
                val path = call.argument<String>("path")
                val mime = call.argument<String>("mime")
                if (path == null) {
                    result.success(false)
                    return
                }
                try {
                    MediaScannerConnection.scanFile(
                        context,
                        arrayOf(path),
                        if (mime != null) arrayOf(mime) else null,
                        null
                    )
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            else -> result.notImplemented()
        }
    }

    companion object {
        /** What the photo phone needs to read its camera folder. */
        fun readPermissions(): List<String> =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                listOf(
                    Manifest.permission.READ_MEDIA_IMAGES,
                    Manifest.permission.READ_MEDIA_VIDEO,
                )
            } else {
                listOf(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
    }
}
