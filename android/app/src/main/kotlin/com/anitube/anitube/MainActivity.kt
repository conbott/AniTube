package com.anitube.anitube

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private val channelName = "anitube/window"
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
