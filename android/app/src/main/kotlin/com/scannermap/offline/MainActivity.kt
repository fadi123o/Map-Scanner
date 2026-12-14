package com.scannermap.offline

import android.Manifest
import android.content.ContentValues
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.OutputStream

class MainActivity : FlutterActivity() {
    private val channelName = "com.scannermap.offline/files"
    private val appFolder = "Scanner Map"
    private val permRequestCode = 4417
    private var pendingCall: MethodCall? = null
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveToDownloads", "saveImageToGallery" -> handleSave(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun needsLegacyPermission(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.Q &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED

    private fun handleSave(call: MethodCall, result: MethodChannel.Result) {
        if (needsLegacyPermission()) {
            pendingCall = call
            pendingResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                permRequestCode
            )
            return
        }
        perform(call, result)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != permRequestCode) return
        val call = pendingCall
        val result = pendingResult
        pendingCall = null
        pendingResult = null
        if (call == null || result == null) return
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            perform(call, result)
        } else {
            result.error("permission_denied", "Storage permission denied", null)
        }
    }

    private fun perform(call: MethodCall, result: MethodChannel.Result) {
        val name = call.argument<String>("fileName")
        val mime = call.argument<String>("mimeType") ?: "application/octet-stream"
        val sourcePath = call.argument<String>("sourcePath")
        val bytes = call.argument<ByteArray>("bytes")
        if (name == null || (sourcePath == null && bytes == null)) {
            result.error("bad_args", "fileName and sourcePath/bytes are required", null)
            return
        }
        val isImage = call.method == "saveImageToGallery"
        val baseDir = if (isImage) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS

        Thread {
            try {
                val shown = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    saveScoped(name, mime, baseDir, isImage, sourcePath, bytes)
                } else {
                    saveLegacy(name, mime, baseDir, sourcePath, bytes)
                }
                runOnUiThread { result.success(shown) }
            } catch (e: Exception) {
                runOnUiThread { result.error("save_failed", e.message, null) }
            }
        }.start()
    }

    private fun writeData(out: OutputStream, sourcePath: String?, bytes: ByteArray?) {
        if (sourcePath != null) {
            FileInputStream(File(sourcePath)).use { it.copyTo(out) }
        } else if (bytes != null) {
            out.write(bytes)
        }
        out.flush()
    }

    private fun saveScoped(
        name: String, mime: String, baseDir: String, isImage: Boolean,
        sourcePath: String?, bytes: ByteArray?
    ): String {
        val collection = if (isImage) {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Downloads.EXTERNAL_CONTENT_URI
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, "$baseDir/$appFolder")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = contentResolver.insert(collection, values)
            ?: throw IllegalStateException("MediaStore insert failed")
        try {
            contentResolver.openOutputStream(uri)?.use { writeData(it, sourcePath, bytes) }
                ?: throw IllegalStateException("Cannot open output stream")
        } catch (e: Exception) {
            contentResolver.delete(uri, null, null)
            throw e
        }
        val done = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
        contentResolver.update(uri, done, null, null)
        return "$baseDir/$appFolder/$name"
    }

    private fun saveLegacy(
        name: String, mime: String, baseDir: String,
        sourcePath: String?, bytes: ByteArray?
    ): String {
        val dir = File(Environment.getExternalStoragePublicDirectory(baseDir), appFolder)
        if (!dir.exists() && !dir.mkdirs()) throw IllegalStateException("Cannot create $dir")
        var target = File(dir, name)
        if (target.exists()) {
            val dot = name.lastIndexOf('.')
            val stem = if (dot > 0) name.substring(0, dot) else name
            val ext = if (dot > 0) name.substring(dot) else ""
            var i = 1
            while (target.exists()) {
                target = File(dir, "$stem ($i)$ext")
                i++
            }
        }
        FileOutputStream(target).use { writeData(it, sourcePath, bytes) }
        MediaScannerConnection.scanFile(this, arrayOf(target.absolutePath), arrayOf(mime), null)
        return "$baseDir/$appFolder/${target.name}"
    }
}
