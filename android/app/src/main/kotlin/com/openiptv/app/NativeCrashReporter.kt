// OpenIPTV, an open-source, ad-free IPTV player.
// Copyright (C) 2026 Hunter-Clipper and OpenIPTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// Source: https://github.com/Hunter-Clipper/OpenIPTV

package com.openiptv.app

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import java.io.File

/**
 * Native half of the optional anonymous crash reports (#150). Read
 * docs/design/anonymous-stats.md for the promise this keeps.
 *
 * When the app dies from an uncaught native exception AND the user turned
 * reports on (the Dart side stores the choice as "flutter.stats_choice" in
 * SharedPreferences), the exception's class name and stack frames are saved to
 * a private file. Nothing leaves the device from here: on the next launch the
 * Dart code reads the file, scrubs it (scrubber.dart) and queues it.
 *
 * The exception MESSAGE is never written, only the class name and the frames.
 */
object NativeCrashReporter {
    private const val PREFS = "FlutterSharedPreferences"
    private const val CHOICE_KEY = "flutter.stats_choice"
    private const val FILE = "telemetry/native_crash.txt"

    fun install(context: Context) {
        val app = context.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, error ->
            try {
                save(app, error)
            } catch (_: Throwable) {
                // Reporting must never get in the way of the normal crash.
            }
            previous?.uncaughtException(thread, error)
        }
    }

    private fun save(context: Context, error: Throwable) {
        val choice = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(CHOICE_KEY, null)
        if (choice != "on") return
        val file = File(context.filesDir, FILE)
        file.parentFile?.mkdirs()
        // First line: class name. Then up to 60 frames, no message.
        val lines = listOf(error.javaClass.name) +
            error.stackTrace.take(60).map { "at $it" }
        file.writeText(lines.joinToString("\n"))
    }

    /** Returns the saved crash (type + stack) and deletes it, or null. */
    fun take(context: Context): Map<String, String>? {
        val file = File(context.filesDir, FILE)
        if (!file.exists()) return null
        return try {
            val text = file.readText()
            val type = text.substringBefore('\n')
            val stack = text.substringAfter('\n', "")
            mapOf("type" to type, "stack" to stack)
        } catch (_: Throwable) {
            null
        } finally {
            file.delete()
        }
    }

    /**
     * Freezes (ANRs) and native crashes (signals) kill the process without
     * running any exception handler, so Android's own exit history is read on
     * the next launch (API 30+). Returns what happened since the last call as
     * {kind: hang|native-crash, type, stack}, newest last, at most 3, and
     * remembers where it stopped so nothing is reported twice. Only the main
     * process counts. Reasons, signal names and code frames only: no messages.
     */
    fun takeExitReports(context: Context, report: Boolean): List<Map<String, String>> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return emptyList()
        val prefs = context.getSharedPreferences("otv_exit_seen", Context.MODE_PRIVATE)
        val seen = prefs.getLong("last_ts", 0L)
        val am = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val exits = try {
            am.getHistoricalProcessExitReasons(context.packageName, 0, 10)
        } catch (_: Throwable) {
            return emptyList()
        }.filter { it.processName == context.packageName && it.timestamp > seen }
        if (exits.isEmpty()) return emptyList()
        prefs.edit().putLong("last_ts", exits.maxOf { it.timestamp }).apply()
        if (!report) return emptyList()
        val out = mutableListOf<Map<String, String>>()
        for (e in exits.sortedBy { it.timestamp }) {
            when (e.reason) {
                ApplicationExitInfo.REASON_ANR ->
                    out += mapOf(
                        "kind" to "hang",
                        "type" to anrLabel(e.description),
                        "stack" to anrMainThread(e),
                    )
                ApplicationExitInfo.REASON_CRASH_NATIVE -> {
                    val (signal, libs) = nativeCrashDetails(e)
                    out += mapOf(
                        "kind" to "native-crash",
                        "type" to if (signal != null) "NativeCrash.$signal" else "NativeCrash",
                        "stack" to libs.joinToString("\n") { "native $it" },
                    )
                }
            }
        }
        return out.takeLast(3)
    }

    /**
     * What Android was waiting for when it declared the freeze, as one of a
     * few fixed labels (never the description text itself, which can name
     * components).
     */
    private fun anrLabel(description: String?): String {
        val d = (description ?: "").lowercase()
        return when {
            "input dispatching" in d -> "ANR.Input"
            "broadcast" in d -> "ANR.Broadcast"
            "executing service" in d || "service" in d -> "ANR.Service"
            "provider" in d -> "ANR.Provider"
            else -> "ANR"
        }
    }

    /**
     * Signal name and the native libraries involved in a native crash, from
     * the tombstone Android keeps (API 31+ it is protobuf; the readable
     * strings in it are enough). Library file names only, never paths, no
     * memory contents. Best effort: anything unexpected gives (null, empty).
     */
    private fun nativeCrashDetails(e: ApplicationExitInfo): Pair<String?, List<String>> = try {
        val bytes = e.traceInputStream?.use { it.readBytes().take(2_000_000).toByteArray() }
            ?: ByteArray(0)
        val text = String(bytes, Charsets.ISO_8859_1).replace(Regex("[^\\x20-\\x7E]"), "\n")
        val signal = Regex("SIG[A-Z0-9]+").find(text)?.value
            ?: Regex("SIG[A-Z0-9]+").find(e.description ?: "")?.value
        val libs = Regex("/(lib[A-Za-z0-9_.+-]{1,60}\\.so)").findAll(text)
            .map { it.groupValues[1] }
            .filter { !it.startsWith("libc.") && !it.startsWith("libm.") && !it.startsWith("libdl.") }
            .distinct().take(8).toList()
        Pair(signal, libs)
    } catch (_: Throwable) {
        Pair(null, emptyList())
    }

    /** The Java frames of the "main" thread from an ANR trace (text). */
    private fun anrMainThread(e: ApplicationExitInfo): String = try {
        val text = e.traceInputStream?.use { it.readBytes().take(1_000_000).toByteArray().toString(Charsets.UTF_8) } ?: ""
        val start = text.indexOf("\"main\" prio=")
        if (start < 0) "" else {
            val block = text.substring(start).substringBefore("\n\n")
            block.lines().filter { it.trim().startsWith("at ") }.take(60).joinToString("\n")
        }
    } catch (_: Throwable) {
        ""
    }

    /** Device facts for a report: maker, model, Android API level. No IDs. */
    fun deviceFacts(): Map<String, Any> = mapOf(
        "manufacturer" to Build.MANUFACTURER,
        "model" to Build.MODEL,
        "sdk" to Build.VERSION.SDK_INT,
    )
}
