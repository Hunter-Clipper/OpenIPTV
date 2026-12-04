// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

package com.openiptv.app

import android.app.Activity
import android.content.Intent
import android.net.VpnService
import android.os.Handler
import android.os.Looper
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.BadConfigException
import com.wireguard.config.Config
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedReader
import java.io.StringReader
import java.util.concurrent.Executors

/**
 * Built-in WireGuard VPN for Settings → Power User Tools (#41), on channel
 * `openiptv/vpn`. Uses the official WireGuard tunnel library (Apache-2.0)
 * in userspace — no root, Android's own VPN permission.
 *
 * The profile text (it holds a private key) is kept by Dart in secure
 * storage and passed in on connect; nothing is stored here.
 *
 * Route "app" sends only OpenIPTV through the tunnel (other apps keep the
 * normal connection); "device" sends everything.
 */
/**
 * Apps kept outside the tunnel in "Whole device" mode (#41): Android
 * Auto's link to the car (Wi-Fi Direct or the head unit's hotspot, local
 * traffic) breaks when a system-wide VPN captures it. Only installed apps
 * are listed — Android refuses to exclude one that isn't.
 */
object VpnExclusions {
    private val packages = listOf("com.google.android.projection.gearhead")

    fun installed(context: android.content.Context): List<String> =
        packages.filter {
            try {
                context.packageManager.getPackageInfo(it, 0)
                true
            } catch (e: android.content.pm.PackageManager.NameNotFoundException) {
                false
            }
        }
}

/** The one WireGuard backend + tunnel, shared with [VpnCloseWatcher]. */
object WireGuardEngine {
    private var backend: GoBackend? = null

    val tunnel = object : Tunnel {
        override fun getName() = "openiptv"
        override fun onStateChange(newState: Tunnel.State) {}
    }

    @Synchronized
    fun backend(context: android.content.Context): GoBackend =
        backend ?: GoBackend(context.applicationContext).also { backend = it }

    fun isUp(context: android.content.Context): Boolean = try {
        backend(context).getState(tunnel) == Tunnel.State.UP
    } catch (e: Exception) {
        false
    }
}

/**
 * Turns the built-in VPN off when OpenIPTV is closed (swiped away from
 * recent apps). Runs only while a VPN is connected; `stopWithTask="false"`
 * makes Android call [onTaskRemoved] instead of stopping it silently. A VPN
 * keeps running while the app is just in the background (e.g. playing in
 * the car), and stops if the app's process ends.
 */
class VpnCloseWatcher : android.app.Service() {
    companion object {
        fun start(context: android.content.Context) {
            try {
                context.startService(Intent(context, VpnCloseWatcher::class.java))
            } catch (e: Exception) {
                // Background start not allowed: nothing to watch from here.
            }
        }

        fun stop(context: android.content.Context) {
            context.stopService(Intent(context, VpnCloseWatcher::class.java))
        }

        /** Disconnects whichever VPN is up. Blocking; call off the main thread. */
        fun stopAll(context: android.content.Context) {
            if (WireGuardEngine.isUp(context)) {
                try {
                    WireGuardEngine.backend(context)
                        .setState(WireGuardEngine.tunnel, Tunnel.State.DOWN, null)
                } catch (e: Exception) {
                    android.util.Log.w("OTV-vpn", "wireguard down: ${e.javaClass.simpleName}")
                }
            }
            if (OpenVpnService.state != "off") OpenVpnNative.stop()
        }
    }

    override fun onBind(intent: Intent?): android.os.IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int =
        START_NOT_STICKY

    override fun onTaskRemoved(rootIntent: Intent?) {
        android.util.Log.i("OTV-vpn", "app closed — disconnecting the VPN")
        Thread {
            stopAll(this)
            stopSelf()
        }.start()
    }
}

class VpnController(private val activity: Activity) : MethodChannel.MethodCallHandler {

    companion object {
        const val PERMISSION_REQUEST = 4712
    }

    private val backend get() = WireGuardEngine.backend(activity)
    private val tunnel = WireGuardEngine.tunnel
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    // A connect waiting for the user to allow the VPN (WireGuard or OpenVPN).
    private var pending: Pair<MethodCall, MethodChannel.Result>? = null

    /** Shows Android's VPN prompt if needed; true when allowed already. */
    private fun allowed(call: MethodCall, result: MethodChannel.Result): Boolean {
        val ask: Intent = VpnService.prepare(activity) ?: return true
        pending?.second?.success("denied")
        pending = call to result
        activity.startActivityForResult(ask, PERMISSION_REQUEST)
        return false
    }

    private fun ovpnConnect(call: MethodCall, result: MethodChannel.Result) {
        if (!allowed(call, result)) return
        // One VPN at a time: bring WireGuard down first.
        work(result) {
            if (backend.getState(tunnel) == Tunnel.State.UP) {
                backend.setState(tunnel, Tunnel.State.DOWN, null)
            }
            OpenVpnService.pending = OpenVpnService.Request(
                profile = call.argument<String>("config") ?: "",
                user = call.argument<String>("user"),
                pass = call.argument<String>("pass"),
                appOnly = (call.argument<String>("route") ?: "app") == "app",
            )
            activity.startService(
                Intent(activity, OpenVpnService::class.java)
                    .setAction(OpenVpnService.ACTION_CONNECT)
            )
            VpnCloseWatcher.start(activity)
            "ok"
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "validate" -> result.success(validate(call.argument<String>("config") ?: ""))
            "connect" -> connect(call, result)
            "disconnect" -> work(result) {
                backend.setState(tunnel, Tunnel.State.DOWN, null)
                VpnCloseWatcher.stop(activity)
                "ok"
            }
            "status" -> work(result) { status() }
            // OpenVPN (OpenVPN 3 core, OpenVpnService).
            "ovpnValidate" -> work(result) {
                OpenVpnNative.validate(call.argument<String>("config") ?: "")
            }
            "ovpnConnect" -> ovpnConnect(call, result)
            "ovpnDisconnect" -> {
                activity.startService(
                    Intent(activity, OpenVpnService::class.java)
                        .setAction(OpenVpnService.ACTION_DISCONNECT)
                )
                VpnCloseWatcher.stop(activity)
                result.success("ok")
            }
            "ovpnStatus" -> {
                val stats = OpenVpnNative.stats()
                result.success(mapOf(
                    "state" to OpenVpnService.state,
                    "error" to OpenVpnService.lastError,
                    "rx" to stats[0],
                    "tx" to stats[1],
                ))
            }
            else -> result.notImplemented()
        }
    }

    /** Null when the profile is usable, else a short reason. */
    private fun validate(text: String): String? = try {
        Config.parse(BufferedReader(StringReader(text)))
        null
    } catch (e: BadConfigException) {
        "${e.section.name.lowercase()}: ${e.reason.name.lowercase().replace('_', ' ')}"
    } catch (e: Exception) {
        e.message ?: "unreadable"
    }

    private fun connect(call: MethodCall, result: MethodChannel.Result) {
        // Android asks the user once to allow OpenIPTV to set up a VPN.
        if (!allowed(call, result)) return
        val text = call.argument<String>("config") ?: ""
        val route = call.argument<String>("route") ?: "app"
        work(result) {
            // One VPN at a time: stop OpenVPN first.
            if (OpenVpnService.state != "off") {
                OpenVpnNative.stop()
                Thread.sleep(500)
            }
            val config = Config.parse(BufferedReader(StringReader(routed(text, route))))
            // Up again with new settings: take it down first.
            if (backend.getState(tunnel) == Tunnel.State.UP) {
                backend.setState(tunnel, Tunnel.State.DOWN, null)
            }
            backend.setState(tunnel, Tunnel.State.UP, config)
            VpnCloseWatcher.start(activity)
            "ok"
        }
    }

    /** From MainActivity.onActivityResult. */
    fun onPermissionResult(granted: Boolean) {
        val (call, result) = pending ?: return
        pending = null
        when {
            !granted -> result.success("denied")
            call.method == "ovpnConnect" -> ovpnConnect(call, result)
            else -> connect(call, result)
        }
    }

    private fun status(): Map<String, Any?> {
        val up = backend.getState(tunnel) == Tunnel.State.UP
        if (!up) return mapOf("up" to false)
        val stats = backend.getStatistics(tunnel)
        val handshake = stats.peers()
            .map { stats.peer(it)?.latestHandshakeEpochMillis() ?: 0L }
            .maxOrNull() ?: 0L
        return mapOf(
            "up" to true,
            "rx" to stats.totalRx(),
            "tx" to stats.totalTx(),
            "handshake" to handshake,
        )
    }

    /**
     * The profile with OpenIPTV's routing choice applied: any
     * Included/ExcludedApplications in the file are replaced.
     */
    private fun routed(text: String, route: String): String {
        val out = StringBuilder()
        var inInterface = false
        for (line in text.lines()) {
            val trimmed = line.trim()
            if (trimmed.startsWith("[")) {
                inInterface = trimmed.equals("[Interface]", ignoreCase = true)
                out.appendLine(line)
                if (inInterface && route == "app") {
                    out.appendLine("IncludedApplications = ${activity.packageName}")
                }
                // Whole device: keep Android Auto's car link out of the tunnel.
                if (inInterface && route != "app") {
                    val keepOut = VpnExclusions.installed(activity)
                    if (keepOut.isNotEmpty()) {
                        out.appendLine("ExcludedApplications = ${keepOut.joinToString(", ")}")
                    }
                }
                continue
            }
            val key = trimmed.substringBefore('=').trim().lowercase()
            if (inInterface &&
                (key == "includedapplications" || key == "excludedapplications")
            ) continue
            out.appendLine(line)
        }
        return out.toString()
    }

    private fun work(result: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            val value = try {
                block()
            } catch (e: BadConfigException) {
                "bad_config"
            } catch (e: Exception) {
                android.util.Log.e("OTV-vpn", "vpn: ${e.javaClass.simpleName}")
                "error"
            }
            main.post { result.success(value) }
        }
    }
}
