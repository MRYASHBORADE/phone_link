package com.yash.net_control

import android.content.Context
import dadb.AdbKeyPair
import dadb.Dadb
import java.io.File
import java.net.ConnectException

/**
 * Starts Shizuku's server without a computer: this app connects to the
 * phone's own adbd over TCP (127.0.0.1:5555) and runs Shizuku's starter, the
 * same thing `adb shell .../libshizuku.so` does from a PC.
 *
 * Needs, once per boot: `adb tcpip 5555` from a computer (or the phone's
 * Wireless debugging port set to 5555 by a tool). Needs, once ever: tap
 * "Always allow" on the "Allow USB debugging?" prompt for "PhoneLink".
 */
object ShizukuStarter {
    private const val PORT = 5555

    // Shizuku's starter is a native lib inside its APK. Glob the ABI folder.
    private const val CMD =
        "p=\$(pm path moe.shizuku.privileged.api | head -n 1 | sed 's/^package://'); " +
            "[ -z \"\$p\" ] && { echo 'phonelink: shizuku missing'; exit 3; }; " +
            "for f in \$(dirname \"\$p\")/lib/*/libshizuku.so; do " +
            "[ -x \"\$f\" ] && exec \"\$f\"; done; " +
            "echo 'phonelink: starter not found'; exit 4"

    @Volatile private var running = false

    /**
     * Blocking: call off the main thread. Returns null on success, else
     * noport (adb over TCP is off) | noauth (prompt not allowed yet) |
     * missing (Shizuku not installed) | busy | fail: <detail>.
     */
    @Synchronized
    fun start(ctx: Context): String? {
        if (running) return "busy"
        running = true
        try {
            val keys = keyPair(ctx)
            // The auth prompt waits for a tap: give it 30 s.
            Dadb.create("127.0.0.1", PORT, keys, connectTimeout = 3000, socketTimeout = 30000)
                .use { adb ->
                    val r = adb.shell(CMD)
                    val out = r.allOutput
                    android.util.Log.i("PhoneLinkShizuku", "starter exit=${r.exitCode}: $out")
                    return when {
                        out.contains("phonelink: shizuku missing") -> "missing"
                        out.contains("exit with 0") || r.exitCode == 0 -> null
                        else -> "fail: " + out.lines().lastOrNull { it.isNotBlank() }
                            .orEmpty().take(80)
                    }
                }
        } catch (e: Throwable) {
            android.util.Log.w("PhoneLinkShizuku", "adb start failed: $e")
            val root = generateSequence(e) { it.cause }.last()
            return when {
                root is ConnectException -> "noport"
                root is java.net.SocketTimeoutException -> "noauth"
                // adbd closes the socket when the key isn't allowed.
                root is java.io.EOFException ||
                    (root.message ?: "").contains("closed", ignoreCase = true) -> "noauth"
                else -> "fail: ${root.javaClass.simpleName}"
            }
        } finally {
            running = false
        }
    }

    /** This app's own adb key, made on first use (shown as "PhoneLink"). */
    private fun keyPair(ctx: Context): AdbKeyPair {
        val dir = File(ctx.filesDir, "adb").apply { mkdirs() }
        val priv = File(dir, "adbkey")
        val pub = File(dir, "adbkey.pub")
        if (!priv.exists() || !pub.exists()) {
            AdbKeyPair.generate(priv, pub)
            pub.writeText(pub.readText().replace(" unknown@unknown", " PhoneLink@phone"))
        }
        return AdbKeyPair.read(priv, pub)
    }
}
