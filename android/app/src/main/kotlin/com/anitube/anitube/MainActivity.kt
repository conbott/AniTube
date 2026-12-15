package com.anitube.anitube

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val channelName = "anitube/window"
    private val downloadsChannelName = "com.anitube/device_downloads"
    private val pickImageRequest = 9042
    private val pickBookmarkRequest = 9043
    private var pendingImageResult: MethodChannel.Result? = null
    private var pendingBookmarkResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setPreventSleep" -> {
                        val prevent = call.argument<Boolean>("prevent") ?: false
                        runOnUiThread {
                            if (prevent) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    "setFullscreen" -> result.success(null)
                    "pickImageFile" -> {
                        pendingImageResult?.success(null)
                        pendingImageResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "image/*"
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, pickImageRequest)
                    }
                    "pickBookmarkFile" -> {
                        pendingBookmarkResult?.success(null)
                        pendingBookmarkResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            // Use */* so Android SAF does not gray out .html, .xml, or .json files.
                            type = "*/*"
                        }
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, pickBookmarkRequest)
                        } catch (e: Exception) {
                            pendingBookmarkResult = null
                            result.error(
                                "PICKER_UNAVAILABLE",
                                e.message ?: "Could not launch file picker.",
                                null
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, downloadsChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToPublicDownloads" -> {
                        val fileName = call.argument<String>("fileName") ?: "book.epub"
                        val mimeType = call.argument<String>("mimeType") ?: "application/epub+zip"
                        val tempFilePath = call.argument<String>("tempFilePath") ?: ""
                        Thread {
                            try {
                                val saved = saveToPublicDownloadsImpl(fileName, mimeType, tempFilePath)
                                runOnUiThread { result.success(saved) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("SAVE_FAILED", e.message ?: "Failed saving download", null)
                                }
                            }
                        }.start()
                    }
                    "readContentUri" -> {
                        val uriStr = call.argument<String>("uri") ?: ""
                        Thread {
                            try {
                                val bytes = readUriOrFileBytes(uriStr)
                                runOnUiThread { result.success(bytes) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("READ_FAILED", e.message ?: "Failed reading download", null)
                                }
                            }
                        }.start()
                    }
                    "deleteContentUri" -> {
                        val uriStr = call.argument<String>("uri") ?: ""
                        Thread {
                            try {
                                val deleted = deleteUriOrFile(uriStr)
                                runOnUiThread { result.success(deleted) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("DELETE_FAILED", e.message ?: "Failed deleting download", null)
                                }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun saveToPublicDownloadsImpl(
        rawFileName: String,
        mimeType: String,
        tempFilePath: String
    ): Map<String, String> {
        val src = File(tempFilePath)
        if (!src.exists()) {
            throw IllegalArgumentException("Source temp file does not exist")
        }
        val cleanName = rawFileName.trim().ifEmpty { "book.epub" }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, cleanName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(
                    MediaStore.Downloads.RELATIVE_PATH,
                    "${Environment.DIRECTORY_DOWNLOADS}/AniTube"
                )
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore returned null URI")
            try {
                contentResolver.openOutputStream(uri)?.use { out ->
                    src.inputStream().use { inp -> inp.copyTo(out) }
                } ?: throw IllegalStateException("Could not open output stream")

                val publish = ContentValues().apply {
                    put(MediaStore.Downloads.IS_PENDING, 0)
                }
                contentResolver.update(uri, publish, null, null)
                val finalName = queryDisplayName(uri) ?: cleanName
                return mapOf(
                    "uri" to uri.toString(),
                    "displayPath" to "Downloads/AniTube/$finalName"
                )
            } catch (e: Exception) {
                try {
                    contentResolver.delete(uri, null, null)
                } catch (_: Exception) {}
                throw e
            }
        }

        @Suppress("DEPRECATION")
        val publicDownloads = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_DOWNLOADS
        )
        val aniDir = File(publicDownloads, "AniTube").apply { mkdirs() }
        var dest = File(aniDir, cleanName)
        if (dest.exists()) {
            val dot = cleanName.lastIndexOf('.')
            val stem = if (dot > 0) cleanName.substring(0, dot) else cleanName
            val ext = if (dot > 0) cleanName.substring(dot) else ""
            var idx = 2
            while (dest.exists() && idx < 1000) {
                dest = File(aniDir, "$stem ($idx)$ext")
                idx++
            }
        }
        src.inputStream().use { inp ->
            FileOutputStream(dest).use { out -> inp.copyTo(out) }
        }
        return mapOf(
            "uri" to dest.absolutePath,
            "displayPath" to "Downloads/AniTube/${dest.name}"
        )
    }

    private fun readUriOrFileBytes(uriOrPath: String): ByteArray {
        if (uriOrPath.startsWith("content://")) {
            val uri = Uri.parse(uriOrPath)
            return contentResolver.openInputStream(uri)?.use { it.readBytes() }
                ?: throw IllegalStateException("Cannot open content URI")
        }
        return File(uriOrPath).readBytes()
    }

    private fun deleteUriOrFile(uriOrPath: String): Boolean {
        if (uriOrPath.startsWith("content://")) {
            val uri = Uri.parse(uriOrPath)
            return contentResolver.delete(uri, null, null) > 0
        }
        val f = File(uriOrPath)
        return if (f.exists()) f.delete() else false
    }

    private fun queryDisplayName(uri: Uri): String? {
        try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) {
                        val name = cursor.getString(idx)
                        if (!name.isNullOrBlank()) return name
                    }
                }
            }
        } catch (_: Exception) {}
        return uri.lastPathSegment
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == pickImageRequest) {
            val pending = pendingImageResult
            pendingImageResult = null
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val uri: Uri = data.data!!
                try {
                    val dir = File(filesDir, "avatars").apply { mkdirs() }
                    val outFile = File(dir, "avatar_${System.currentTimeMillis()}.jpg")
                    contentResolver.openInputStream(uri)?.use { input ->
                        FileOutputStream(outFile).use { output ->
                            input.copyTo(output)
                        }
                    }
                    pending?.success(outFile.absolutePath)
                } catch (_: Exception) {
                    pending?.success(null)
                }
            } else {
                pending?.success(null)
            }
        } else if (requestCode == pickBookmarkRequest) {
            val pending = pendingBookmarkResult
            pendingBookmarkResult = null
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val uri: Uri = data.data!!
                Thread {
                    try {
                        val displayName = queryDisplayName(uri) ?: "bookmarks.html"
                        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                        if (bytes == null) {
                            runOnUiThread {
                                pending?.error(
                                    "READ_FAILED",
                                    "Could not open selected file stream.",
                                    null
                                )
                            }
                            return@Thread
                        }
                        if (bytes.size > 512 * 1024) {
                            // Avoid Android Binder TransactionTooLargeException for very large exports.
                            val dir = File(cacheDir, "bookmark_imports").apply { mkdirs() }
                            val tmpFile = File(dir, "import_${System.currentTimeMillis()}.dat")
                            FileOutputStream(tmpFile).use { it.write(bytes) }
                            runOnUiThread {
                                pending?.success(
                                    mapOf(
                                        "name" to displayName,
                                        "path" to tmpFile.absolutePath
                                    )
                                )
                            }
                        } else {
                            runOnUiThread {
                                pending?.success(
                                    mapOf(
                                        "name" to displayName,
                                        "bytes" to bytes
                                    )
                                )
                            }
                        }
                    } catch (e: Exception) {
                        runOnUiThread {
                            pending?.error(
                                "READ_FAILED",
                                e.message ?: "Failed to read selected file.",
                                null
                            )
                        }
                    }
                }.start()
            } else {
                pending?.success(null)
            }
        }
    }
}
