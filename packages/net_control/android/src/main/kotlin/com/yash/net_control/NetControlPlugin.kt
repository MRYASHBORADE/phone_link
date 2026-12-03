package com.yash.net_control

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.IBinder
import android.telephony.ServiceState
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.lsposed.hiddenapibypass.HiddenApiBypass
import rikka.shizuku.Shizuku
import rikka.shizuku.ShizukuBinderWrapper
import rikka.shizuku.SystemServiceHelper

/**
 * Network mode of this phone (what *#*#4636#*#* "Set preferred network type"
 * changes), done through Shizuku because it needs MODIFY_PHONE_STATE.
 *
 * Methods (phone_link/net):
 *   status            -> {shizuku, mode, mask, voice, data, rat, error}
 *   setMode {mode}    -> {ok, error}        mode: nr | nrlte | lte
 *   requestPermission -> bool               shows Shizuku's allow dialog
 *   openShizuku       -> bool               opens the Shizuku app (or its store page)
 *   setShutdownRevert {on} -> null          switch back to nrlte when the phone shuts down
 *   watchShizuku {on} -> null               notify the moment Shizuku stops (or is fine again)
 *   startShizuku      -> {ok, error}        start Shizuku via own adbd (see ShizukuStarter)
 *   lockScreen        -> {ok, error}        screen off + lock (error: noaccess | old | fail)
 *   lockReady         -> bool               lock service turned on in Accessibility
 *   openLockSettings  -> bool               opens Settings > Accessibility
 *
 * shizuku: ok | noperm | off (not started) | missing (not installed) | old
 * mode:    nr | nrlte | lte | other | null (unknown)
 */
class NetControlPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {

    private lateinit var context: Context
    private var methods: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, "phone_link/net").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods?.setMethodCallHandler(null)
        methods = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "status" -> result.success(status())
            "setMode" -> {
                val mode = call.argument<String>("mode") ?: ""
                result.success(setModeResult(context, mode))
            }
            "battery" -> result.success(battery())
            "requestPermission" -> result.success(requestPermission())
            "openShizuku" -> result.success(openShizuku())
            "setShutdownRevert" -> {
                setShutdownRevert(context, call.argument<Boolean>("on") == true)
                result.success(null)
            }
            "startShizuku" -> {
                val app = context
                Thread {
                    val err = ShizukuStarter.start(app)
                    android.os.Handler(android.os.Looper.getMainLooper()).post {
                        result.success(mapOf("ok" to (err == null), "error" to err))
                    }
                }.start()
            }
            "lockScreen" -> {
                val err = LockService.lock(context)
                result.success(mapOf("ok" to (err == null), "error" to err))
            }
            "lockReady" -> result.success(LockService.enabled(context))
            "openLockSettings" -> result.success(openLockSettings())
            "watchShizuku" -> {
                watchShizuku(context, call.argument<Boolean>("on") == true)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    // ------------------------------------------------------------ status

    private fun status(): Map<String, Any?> {
        val out = HashMap<String, Any?>()
        val sh = shizukuState(context)
        out["shizuku"] = sh
        updateAlert(context, sh)
        if (sh == "ok") {
            try {
                val (mode, mask) = readMode(context)
                out["mode"] = mode
                out["mask"] = mask
            } catch (e: Throwable) {
                out["error"] = short(e)
            }
        }
        readSignal(out)
        return out
    }

    /** Signal needs only READ_PHONE_STATE (already granted for call alerts). */
    private fun readSignal(out: HashMap<String, Any?>) {
        if (!granted(Manifest.permission.READ_PHONE_STATE)) return
        try {
            val tm = telephonyFor(context)
            val ss: ServiceState? = tm.serviceState
            val voice = ss?.state == ServiceState.STATE_IN_SERVICE
            @Suppress("MissingPermission")
            val dataType = tm.dataNetworkType
            val data = dataType != TelephonyManager.NETWORK_TYPE_UNKNOWN
            out["voice"] = voice
            out["data"] = data
            out["rat"] = when (dataType) {
                TelephonyManager.NETWORK_TYPE_NR -> "5G SA"
                TelephonyManager.NETWORK_TYPE_LTE ->
                    // NSA: LTE anchor with a 5G leg. Only visible in the dump.
                    if (ss?.toString()?.contains("nrState=CONNECTED") == true) "5G NSA" else "4G"
                TelephonyManager.NETWORK_TYPE_UNKNOWN -> if (voice) "voice only" else "none"
                TelephonyManager.NETWORK_TYPE_HSPAP,
                TelephonyManager.NETWORK_TYPE_HSPA,
                TelephonyManager.NETWORK_TYPE_HSDPA,
                TelephonyManager.NETWORK_TYPE_HSUPA,
                TelephonyManager.NETWORK_TYPE_UMTS -> "3G"
                TelephonyManager.NETWORK_TYPE_EDGE,
                TelephonyManager.NETWORK_TYPE_GPRS -> "2G"
                else -> "other"
            }
        } catch (_: Throwable) {
        }
    }

    // ----------------------------------------------------------- battery

    /**
     * {pct, mv, ma, charging, plug, temp10}. No permission needed.
     * ma: positive = charging (into the battery), negative = draining.
     */
    private fun battery(): Map<String, Any?> {
        val out = HashMap<String, Any?>()
        try {
            val sticky = context.registerReceiver(
                null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)
            )
            val bm = context.getSystemService(Context.BATTERY_SERVICE) as BatteryManager
            var pct = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
            if (pct !in 0..100 && sticky != null) {
                val level = sticky.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                val scale = sticky.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
                if (level >= 0 && scale > 0) pct = level * 100 / scale
            }
            if (pct in 0..100) out["pct"] = pct

            val status = sticky?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val plugged = sticky?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0
            val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            out["charging"] = charging
            out["plug"] = when (plugged) {
                BatteryManager.BATTERY_PLUGGED_AC -> "AC"
                BatteryManager.BATTERY_PLUGGED_USB -> "USB"
                BatteryManager.BATTERY_PLUGGED_WIRELESS -> "wireless"
                else -> null
            }
            if (status == BatteryManager.BATTERY_STATUS_FULL) out["full"] = true

            val mv = sticky?.getIntExtra(BatteryManager.EXTRA_VOLTAGE, -1) ?: -1
            // Some phones report volts instead of millivolts.
            if (mv > 0) out["mv"] = if (mv < 100) mv * 1000 else mv

            val t = sticky?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
                ?: Int.MIN_VALUE
            if (t != Int.MIN_VALUE) out["temp10"] = t

            val now = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW)
            val avg = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_AVERAGE)
            val counter = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CHARGE_COUNTER)
            val fromCounter = counterCurrentMa(counter)
            android.util.Log.d(
                "PhoneLinkBattery",
                "now=$now avg=$avg counter=$counter est=$fromCounter " +
                    "mv=${out["mv"]} charging=$charging plug=${out["plug"]}"
            )
            val raw = listOf(now, avg).firstOrNull { it != Int.MIN_VALUE && it != 0 }
            if (raw != null) {
                // Should be microamps, but some phones report milliamps.
                val abs = kotlin.math.abs(raw.toLong())
                val ma = if (abs < 10_000) abs else abs / 1000
                // Phones disagree on the sign: take the direction from the
                // charging state instead.
                out["ma"] = if (charging) ma else -ma
            } else if (fromCounter != null) {
                // No current sensor reading: average from the charge counter.
                out["ma"] = fromCounter
                out["est"] = true
            }
        } catch (_: Throwable) {
        }
        return out
    }

    private fun granted(p: String) =
        context.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    // ---------------------------------------------------------- shizuku

    private fun requestPermission(): Boolean = try {
        if (Shizuku.pingBinder() &&
            Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED
        ) {
            Shizuku.requestPermission(REQUEST_CODE)
            true
        } else {
            false
        }
    } catch (_: Throwable) {
        false
    }

    private fun openShizuku(): Boolean {
        val intent = shizukuIntent(context)
        return try {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun openLockSettings(): Boolean = try {
        context.startActivity(
            Intent(android.provider.Settings.ACTION_ACCESSIBILITY_SETTINGS)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        true
    } catch (_: Throwable) {
        false
    }

    companion object {
        private const val SHIZUKU_PKG = "moe.shizuku.privileged.api"
        private const val REQUEST_CODE = 4636

        // Bit for network type T is 1 << (T - 1) (TelephonyManager.NETWORK_TYPE_*).
        private const val BIT_LTE = 1L shl 12      // NETWORK_TYPE_LTE = 13
        private const val BIT_IWLAN = 1L shl 17    // NETWORK_TYPE_IWLAN = 18
        private const val BIT_LTE_CA = 1L shl 18   // NETWORK_TYPE_LTE_CA = 19
        private const val BIT_NR = 1L shl 19       // NETWORK_TYPE_NR = 20

        // RIL preferred-network modes, used before Android 12.
        private const val RIL_LTE_ONLY = 11
        private const val RIL_NR_ONLY = 23
        private const val RIL_NR_LTE = 24

        private const val REASON_USER = 0 // TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER

        // Charge counter (µAh) samples, for phones without a current reading.
        private var counterBaseUah = Int.MIN_VALUE
        private var counterBaseMs = 0L
        private var counterMa: Long? = null

        /**
         * Average current (mA, + = charging) from how much the charge counter
         * moved over at least 20 s. Keeps the last value between updates.
         */
        @Synchronized
        fun counterCurrentMa(uah: Int): Long? {
            if (uah == Int.MIN_VALUE || uah <= 0) return null
            val t = android.os.SystemClock.elapsedRealtime()
            if (counterBaseUah == Int.MIN_VALUE || t - counterBaseMs > 10 * 60_000L) {
                counterBaseUah = uah
                counterBaseMs = t
                counterMa = null
                return null
            }
            val dt = t - counterBaseMs
            if (dt >= 20_000L && uah != counterBaseUah) {
                // µAh / ms -> mA : (µAh * 3600000 / ms) / 1000
                counterMa = (uah - counterBaseUah).toLong() * 3600L / dt
                counterBaseUah = uah
                counterBaseMs = t
            }
            return counterMa
        }

        private const val ALERT_CHANNEL = "shizuku_down_v1"
        private const val ALERT_ID = 4637

        @Volatile private var watchOn = false
        private var listenersAdded = false
        private var alertShown: String? = null // state the alert shows, null = none

        fun shizukuIntent(ctx: Context): Intent =
            ctx.packageManager.getLaunchIntentForPackage(SHIZUKU_PKG) ?: Intent(
                Intent.ACTION_VIEW,
                Uri.parse("https://play.google.com/store/apps/details?id=$SHIZUKU_PKG")
            )

        /**
         * Shizuku's server can be killed at any time (USB mode change, adbd
         * restart, MIUI). Its binder-dead callback tells us at once, so the
         * alert doesn't wait for the next status poll.
         */
        @Synchronized
        fun watchShizuku(ctx: Context, on: Boolean) {
            val app = ctx.applicationContext
            watchOn = on
            if (on && !listenersAdded) {
                listenersAdded = true
                try {
                    Shizuku.addBinderDeadListener {
                        android.util.Log.w("PhoneLinkShizuku", "Shizuku binder died")
                        updateAlert(app, shizukuState(app))
                    }
                    // Sticky: also fires now if Shizuku is already up.
                    Shizuku.addBinderReceivedListenerSticky {
                        updateAlert(app, shizukuState(app))
                    }
                } catch (e: Throwable) {
                    android.util.Log.w("PhoneLinkShizuku", "listener failed: $e")
                }
            }
            updateAlert(app, shizukuState(app))
        }

        /** Show the alert for a bad state, clear it when ok or not watching. */
        @Synchronized
        fun updateAlert(ctx: Context, state: String) {
            val want = if (watchOn && state != "ok") state else null
            if (want == alertShown) return
            val nm = ctx.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            try {
                if (want == null) {
                    nm.cancel(ALERT_ID)
                } else {
                    nm.notify(ALERT_ID, buildAlert(ctx, nm, want))
                }
                alertShown = want
            } catch (e: Throwable) {
                android.util.Log.w("PhoneLinkShizuku", "alert failed: $e")
            }
        }

        private fun buildAlert(ctx: Context, nm: NotificationManager, state: String): Notification {
            val (title, text) = when (state) {
                "off" -> "Shizuku stopped" to
                    "Network switching is paused. Tap to open Shizuku and start it again."
                "noperm" -> "Shizuku: allow Phone Link" to
                    "Shizuku runs but Phone Link lost its permission. Tap to open Shizuku."
                "old" -> "Shizuku too old" to "Update Shizuku to use network switching."
                "missing" -> "Shizuku is not installed" to
                    "Network switching needs Shizuku. Tap to install it."
                else -> "Shizuku not available" to "Tap to open Shizuku."
            }
            val pi = PendingIntent.getActivity(
                ctx, ALERT_ID,
                shizukuIntent(ctx).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                if (nm.getNotificationChannel(ALERT_CHANNEL) == null) {
                    nm.createNotificationChannel(
                        NotificationChannel(
                            ALERT_CHANNEL, "Shizuku stopped",
                            NotificationManager.IMPORTANCE_HIGH
                        ).apply {
                            description = "When Shizuku stops, network switching stops working"
                        }
                    )
                }
                Notification.Builder(ctx, ALERT_CHANNEL)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(ctx).setPriority(Notification.PRIORITY_HIGH)
                    .setDefaults(Notification.DEFAULT_ALL)
            }
            return b.setSmallIcon(android.R.drawable.stat_notify_error)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setContentIntent(pi)
                .setAutoCancel(true)
                .setCategory(Notification.CATEGORY_ERROR)
                .build()
        }

        @Volatile private var bypassDone = false
        @Volatile private var revertOnShutdown = false
        private var shutdownReceiver: BroadcastReceiver? = null

        fun shizukuState(ctx: Context): String {
            return try {
                if (!Shizuku.pingBinder()) {
                    if (installed(ctx)) "off" else "missing"
                } else if (Shizuku.isPreV11()) {
                    "old"
                } else if (Shizuku.checkSelfPermission() != PackageManager.PERMISSION_GRANTED) {
                    "noperm"
                } else {
                    "ok"
                }
            } catch (_: Throwable) {
                if (installed(ctx)) "off" else "missing"
            }
        }

        private fun installed(ctx: Context): Boolean = try {
            ctx.packageManager.getPackageInfo(SHIZUKU_PKG, 0)
            true
        } catch (_: Throwable) {
            false
        }

        fun maskFor(mode: String): Long? = when (mode) {
            "nr" -> BIT_NR
            "nrlte" -> BIT_NR or BIT_LTE or BIT_LTE_CA
            "lte" -> BIT_LTE or BIT_LTE_CA
            else -> null
        }

        fun modeOfMask(mask: Long): String {
            val m = mask and BIT_IWLAN.inv() // Wi-Fi calling bit doesn't matter
            return when {
                m == BIT_NR -> "nr"
                m == (BIT_NR or BIT_LTE or BIT_LTE_CA) || m == (BIT_NR or BIT_LTE) -> "nrlte"
                m == (BIT_LTE or BIT_LTE_CA) || m == BIT_LTE -> "lte"
                else -> "other"
            }
        }

        private fun modeOfRil(v: Int): String = when (v) {
            RIL_NR_ONLY -> "nr"
            RIL_NR_LTE -> "nrlte"
            RIL_LTE_ONLY -> "lte"
            else -> "other"
        }

        private fun ril(mode: String): Int? = when (mode) {
            "nr" -> RIL_NR_ONLY
            "nrlte" -> RIL_NR_LTE
            "lte" -> RIL_LTE_ONLY
            else -> null
        }

        /** The SIM that carries calls and data (one SIM on the calling phone). */
        fun subId(): Int {
            var s = SubscriptionManager.getDefaultDataSubscriptionId()
            if (s == SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                s = SubscriptionManager.getDefaultVoiceSubscriptionId()
            }
            if (s == SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                s = SubscriptionManager.getDefaultSubscriptionId()
            }
            return s
        }

        fun telephonyFor(ctx: Context): TelephonyManager {
            val tm = ctx.getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
            val s = subId()
            return if (s != SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                tm.createForSubscriptionId(s)
            } else {
                tm
            }
        }

        /**
         * ITelephony proxy whose calls run in the phone process as the shell
         * user (through Shizuku), which holds MODIFY_PHONE_STATE.
         */
        private fun telephony(): Pair<Class<*>, Any> {
            if (!bypassDone && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                HiddenApiBypass.addHiddenApiExemptions("L")
                bypassDone = true
            }
            val raw = SystemServiceHelper.getSystemService("phone")
                ?: throw IllegalStateException("phone service not found")
            val binder = ShizukuBinderWrapper(raw)
            val itf = Class.forName("com.android.internal.telephony.ITelephony")
            val stub = Class.forName("com.android.internal.telephony.ITelephony\$Stub")
            val proxy = stub.getMethod("asInterface", IBinder::class.java).invoke(null, binder)
                ?: throw IllegalStateException("no ITelephony")
            return itf to proxy
        }

        private fun method(c: Class<*>, name: String, vararg types: Class<*>) = try {
            c.getMethod(name, *types)
        } catch (_: NoSuchMethodException) {
            null
        }

        /** Returns (mode, user bitmask or null). */
        fun readMode(ctx: Context): Pair<String, Long?> {
            val (itf, t) = telephony()
            val sub = subId()
            val int = Int::class.javaPrimitiveType!!
            val get = method(itf, "getAllowedNetworkTypesForReason", int, int)
            if (get != null) {
                val mask = get.invoke(t, sub, REASON_USER) as Long
                return modeOfMask(mask) to mask
            }
            val old = method(itf, "getPreferredNetworkType", int)
                ?: throw IllegalStateException("unsupported Android version")
            return modeOfRil(old.invoke(t, sub) as Int) to null
        }

        fun setMode(ctx: Context, mode: String) {
            val (itf, t) = telephony()
            val sub = subId()
            if (sub == SubscriptionManager.INVALID_SUBSCRIPTION_ID) {
                throw IllegalStateException("no SIM")
            }
            val int = Int::class.javaPrimitiveType!!
            val long = Long::class.javaPrimitiveType!!
            val set = method(itf, "setAllowedNetworkTypesForReason", int, int, long)
            val ok: Boolean = if (set != null) {
                val mask = maskFor(mode) ?: throw IllegalArgumentException("bad mode $mode")
                set.invoke(t, sub, REASON_USER, mask) as Boolean
            } else {
                val old = method(itf, "setPreferredNetworkType", int, int)
                    ?: throw IllegalStateException("unsupported Android version")
                val v = ril(mode) ?: throw IllegalArgumentException("bad mode $mode")
                old.invoke(t, sub, v) as Boolean
            }
            if (!ok) throw IllegalStateException("phone refused")
        }

        fun setModeResult(ctx: Context, mode: String): Map<String, Any?> {
            val sh = shizukuState(ctx)
            if (sh != "ok") return mapOf("ok" to false, "error" to "shizuku $sh")
            return try {
                setMode(ctx, mode)
                mapOf("ok" to true)
            } catch (e: Throwable) {
                mapOf("ok" to false, "error" to short(e))
            }
        }

        fun short(e: Throwable): String {
            val root = generateSequence(e) { it.cause }.last()
            val s = "${root.javaClass.simpleName}: ${root.message ?: ""}"
            return if (s.length > 100) s.substring(0, 100) else s
        }

        /**
         * After a reboot Shizuku is stopped, so 5G only couldn't be undone
         * remotely. Undo it while Shizuku still runs, as the phone shuts down.
         */
        @Synchronized
        fun setShutdownRevert(ctx: Context, on: Boolean) {
            revertOnShutdown = on
            if (shutdownReceiver != null) return
            val r = object : BroadcastReceiver() {
                override fun onReceive(c: Context, intent: Intent) {
                    if (!revertOnShutdown) return
                    try {
                        setMode(c, "nrlte")
                    } catch (_: Throwable) {
                    }
                }
            }
            try {
                val app = ctx.applicationContext
                val filter = IntentFilter(Intent.ACTION_SHUTDOWN)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    app.registerReceiver(r, filter, Context.RECEIVER_EXPORTED)
                } else {
                    app.registerReceiver(r, filter)
                }
                shutdownReceiver = r
            } catch (_: Throwable) {
            }
        }
    }
}
