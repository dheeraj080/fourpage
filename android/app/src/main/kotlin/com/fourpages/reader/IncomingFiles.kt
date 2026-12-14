package com.fourpages.reader

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * `fourpages/incoming`: book files opened from another app ("Open with") or
 * shared to Fourpage.
 *
 * Content URIs only stay readable for as long as the activity's grant lasts,
 * so every file is copied into the app cache first. Dart takes the copied
 * paths at startup and on resume (and is pinged when a new intent arrives).
 */
class IncomingFiles(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        private const val MAX_FILES = 20
        private const val CACHE_MAX_AGE_MS = 24 * 60 * 60 * 1000L
    }

    private val channel = MethodChannel(messenger, "fourpages/incoming")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val copier = Executors.newSingleThreadExecutor()
    private val pending = ArrayList<Map<String, String>>()
    private var counter = 0

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "takeIncomingFiles" -> result.success(take())
                else -> result.notImplemented()
            }
        }
        cleanCache()
        collect(activity.intent)
    }

    fun onNewIntent(intent: Intent) = collect(intent)

    /** Dart has imported these (or will retry later); stop offering them. */
    private fun take(): List<Map<String, String>> {
        val files = ArrayList(pending)
        pending.clear()
        return files
    }

    private fun collect(intent: Intent?) {
        if (intent == null) return
        val uris = when (intent.action) {
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            Intent.ACTION_SEND -> listOfNotNull(streamExtra(intent))
            Intent.ACTION_SEND_MULTIPLE -> multiStreamExtra(intent)
            else -> emptyList()
        }
        if (uris.isEmpty()) return

        // Consume the intent: a configuration change (rotation) must not copy
        // the same files again. SystemChannel already read its own action extra.
        intent.data = null
        intent.removeExtra(Intent.EXTRA_STREAM)
        intent.clipData = null

        val batch = uris.take(MAX_FILES)
        copier.execute {
            val copied = batch.mapNotNull { copy(it) }
            mainHandler.post {
                if (copied.isEmpty()) return@post
                pending.addAll(copied)
                // Wake Dart if it is listening. If it isn't yet, the pending
                // files are returned by the next takeIncomingFiles call.
                channel.invokeMethod("incomingFiles", null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun streamExtra(intent: Intent): Uri? = intent.getParcelableExtra(Intent.EXTRA_STREAM)

    @Suppress("DEPRECATION")
    private fun multiStreamExtra(intent: Intent): List<Uri> =
        intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()

    private fun copy(uri: Uri): Map<String, String>? {
        val display = displayName(uri) ?: uri.lastPathSegment ?: "book"
        val mime = try {
            activity.contentResolver.getType(uri)
        } catch (_: Exception) {
            null
        }
        val fileName =  withExtension(safeName(display), mime)
        val dir = File(activity.cacheDir, "incoming")
        if (!dir.exists() && !dir.mkdirs()) return null
        val target = File(dir, "${System.currentTimeMillis()}-${counter++}-$fileName")

        return try {
            val input = when (uri.scheme) {
                "file" -> uri.path?.let { File(it).inputStream() }
                else -> activity.contentResolver.openInputStream(uri)
            } ?: return null
            input.use { source -> target.outputStream().use { sink -> source.copyTo(sink) } }
            if (target.length() == 0L) {
                target.delete()
                null
            } else {
                mapOf("path" to target.absolutePath, "name" to fileName)
            }
        } catch (_: Exception) {
            target.delete()
            null
        }
    }

    private fun displayName(uri: Uri): String? {
        if (uri.scheme == "file") return uri.lastPathSegment
        return try {
            activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun safeName(name: String): String {
        val cleaned = name
            .replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001F]"), "_")
            .trim()
        return (if (cleaned.isEmpty()) "book" else cleaned).take(120)
    }

    /** Picked files sometimes arrive with no extension; the converter needs one. */
    private fun withExtension(name: String, mime: String?): String {
        if (name.substringAfterLast('.', "").isNotEmpty()) return name
        val ext = when (mime) {
            "application/epub+zip" -> ".epub"
            "application/pdf" -> ".pdf"
            "text/plain" -> ".txt"
            "text/markdown" -> ".md"
            "text/html" -> ".html"
            "application/msword" -> ".doc"
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" -> ".docx"
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" -> ".pptx"
            "application/vnd.ms-powerpoint" -> ".ppt"
            else -> return name
        }
        return name + ext
    }

    private fun cleanCache() {
        val dir = File(activity.cacheDir, "incoming")
        val cutoff = System.currentTimeMillis() - CACHE_MAX_AGE_MS
        try {
            dir.listFiles()?.forEach { file ->
                if (file.lastModified() < cutoff) file.delete()
            }
        } catch (_: Exception) {
            // A cache cleanup must never stop a shared file from opening.
        }
    }
}
