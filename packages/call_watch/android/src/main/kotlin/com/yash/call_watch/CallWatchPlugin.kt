package com.yash.call_watch

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Registered in every Flutter engine, including the background service's,
 * so the link task can watch calls without the UI being open.
 *
 * Events (phone_link/call_events): {state: ringing|offhook|idle, number, name}
 * Methods (phone_link/call): endCall, answerCall, sendSms {number, text}, permissions
 */
class CallWatchPlugin : FlutterPlugin, MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private lateinit var context: Context
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var receiver: BroadcastReceiver? = null
    private val main = Handler(Looper.getMainLooper())

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "phone_link/call").also {
            it.setMethodCallHandler(this)
        }
        events = EventChannel(binding.binaryMessenger, "phone_link/call_events").also {
            it.setStreamHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        unregister()
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        methods = null
        events = null
    }

    // ------------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "endCall" -> result.success(endCall())
            "answerCall" -> result.success(answerCall())
            "sendSms" -> result.success(
                sendSms(call.argument<String>("number"), call.argument<String>("text"))
            )
            "permissions" -> result.success(
                mapOf(
                    "phoneState" to granted(Manifest.permission.READ_PHONE_STATE),
                    "callLog" to granted(Manifest.permission.READ_CALL_LOG),
                    "contacts" to granted(Manifest.permission.READ_CONTACTS),
                    "answer" to (Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                        granted(Manifest.permission.ANSWER_PHONE_CALLS)),
                    "sms" to granted(Manifest.permission.SEND_SMS),
                )
            )
            else -> result.notImplemented()
        }
    }

    private fun granted(p: String) =
        context.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    @SuppressLint("MissingPermission")
    private fun endCall(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return false
        if (!granted(Manifest.permission.ANSWER_PHONE_CALLS)) return false
        return try {
            val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            @Suppress("DEPRECATION")
            tm.endCall()
        } catch (e: Exception) {
            false
        }
    }

    /** Picks up the ringing call on this phone. Android 8+ with ANSWER_PHONE_CALLS. */
    @SuppressLint("MissingPermission")
    private fun answerCall(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!granted(Manifest.permission.ANSWER_PHONE_CALLS)) return false
        return try {
            val tm = context.getSystemService(Context.TELECOM_SERVICE) as TelecomManager
            val phone = context.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            @Suppress("DEPRECATION")
            if (phone.callState != TelephonyManager.CALL_STATE_RINGING) return false
            tm.acceptRingingCall()
            true
        } catch (e: Exception) {
            false
        }
    }

    /**
     * Texts [number] from the default SMS SIM. Returns "sent" (handed to the
     * modem), "nonumber", "noperm" or "failed".
     */
    private fun sendSms(number: String?, text: String?): String {
        if (number.isNullOrBlank()) return "nonumber"
        if (text.isNullOrBlank()) return "failed"
        if (!granted(Manifest.permission.SEND_SMS)) return "noperm"
        return try {
            val sms: SmsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val base = context.getSystemService(SmsManager::class.java)
                val sub = SubscriptionManager.getDefaultSmsSubscriptionId()
                if (sub != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                    base.createForSubscriptionId(sub)
                } else {
                    base
                }
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            }
            val parts = sms.divideMessage(text)
            if (parts.size > 1) {
                sms.sendMultipartTextMessage(number, null, parts, null, null)
            } else {
                sms.sendTextMessage(number, null, text, null, null)
            }
            "sent"
        } catch (e: Exception) {
            "failed"
        }
    }

    // -------------------------------------------------------------- events

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        register()
        // Report the state at subscribe time so a restart mid-call is handled.
        try {
            if (granted(Manifest.permission.READ_PHONE_STATE)) {
                val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
                @Suppress("DEPRECATION")
                val s = when (tm.callState) {
                    TelephonyManager.CALL_STATE_RINGING -> "ringing"
                    TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
                    else -> "idle"
                }
                emit(s, null)
            }
        } catch (_: Exception) {
        }
    }

    override fun onCancel(arguments: Any?) {
        unregister()
        sink = null
    }

    private fun register() {
        if (receiver != null) return
        val r = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context, intent: Intent) {
                val s = when (intent.getStringExtra(TelephonyManager.EXTRA_STATE)) {
                    TelephonyManager.EXTRA_STATE_RINGING -> "ringing"
                    TelephonyManager.EXTRA_STATE_OFFHOOK -> "offhook"
                    TelephonyManager.EXTRA_STATE_IDLE -> "idle"
                    else -> return
                }
                // Android sends this broadcast twice; only one copy carries the
                // number, and only if READ_CALL_LOG is granted.
                @Suppress("DEPRECATION")
                val number = intent.getStringExtra(TelephonyManager.EXTRA_INCOMING_NUMBER)
                emit(s, number)
            }
        }
        val filter = IntentFilter(TelephonyManager.ACTION_PHONE_STATE_CHANGED)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(r, filter, Context.RECEIVER_EXPORTED)
            } else {
                context.registerReceiver(r, filter)
            }
            receiver = r
        } catch (_: Exception) {
        }
    }

    private fun unregister() {
        val r = receiver ?: return
        receiver = null
        try {
            context.unregisterReceiver(r)
        } catch (_: Exception) {
        }
    }

    private fun emit(state: String, number: String?) {
        val num = number?.takeIf { it.isNotBlank() }
        val name = num?.let { lookupName(it) }
        val event = mapOf("state" to state, "number" to num, "name" to name)
        main.post { sink?.success(event) }
    }

    private fun lookupName(number: String): String? {
        if (!granted(Manifest.permission.READ_CONTACTS)) return null
        return try {
            val uri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(number)
            )
            context.contentResolver.query(
                uri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
        } catch (_: Exception) {
            null
        }
    }
}
