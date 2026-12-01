package app.aetherdrop.aetherdrop

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {
    private val CHANNEL = "app.aetherdrop/share_intent"
    private var methodChannel: MethodChannel? = null
    private var pendingSharedData: Map<String, Any?>? = null
    private val executor = Executors.newSingleThreadExecutor()
    private val ioPool = Executors.newCachedThreadPool()
    private val openStreams = ConcurrentHashMap<Int, InputStream>()
    private val nextStreamId = AtomicInteger(1)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialSharedData" -> {
                    val data = pendingSharedData
                    pendingSharedData = null
                    result.success(data)
                }
                "clearSharedCache" -> {
                    executor.execute {
                        cleanStagingCache()
                    }
                    result.success(true)
                }
                "getContentSize" -> {
                    val uriStr = call.argument<String>("uri")
                    ioPool.execute {
                        var size = 0L
                        try {
                            if (!uriStr.isNullOrBlank()) {
                                val uri = Uri.parse(uriStr)
                                contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                                    if (cursor.moveToFirst() && sizeIndex != -1 && !cursor.isNull(sizeIndex)) {
                                        size = cursor.getLong(sizeIndex)
                                    }
                                }
                                if (size <= 0L) {
                                    contentResolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                                        if (afd.length > 0) size = afd.length
                                    }
                                }
                            }
                        } catch (_: Exception) {
                        }
                        runOnUiThread { result.success(size) }
                    }
                }
                "openContentStream" -> {
                    val uriStr = call.argument<String>("uri")
                    ioPool.execute {
                        try {
                            if (uriStr.isNullOrBlank()) {
                                runOnUiThread { result.success(-1) }
                                return@execute
                            }
                            val uri = Uri.parse(uriStr)
                            val raw = contentResolver.openInputStream(uri)
                            if (raw == null) {
                                runOnUiThread { result.success(-1) }
                                return@execute
                            }
                            val buffered = BufferedInputStream(raw, 256 * 1024)
                            val id = nextStreamId.getAndIncrement()
                            openStreams[id] = buffered
                            runOnUiThread { result.success(id) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("open_stream_error", e.message, null) }
                        }
                    }
                }
                "readContentChunk" -> {
                    val streamId = call.argument<Int>("streamId") ?: -1
                    val chunkSize = (call.argument<Int>("chunkSize") ?: 524288).coerceIn(4096, 1048576)
                    ioPool.execute {
                        val stream = openStreams[streamId]
                        if (stream == null) {
                            runOnUiThread { result.success(null) }
                            return@execute
                        }
                        try {
                            val buffer = ByteArray(chunkSize)
                            var totalRead = 0
                            while (totalRead < chunkSize) {
                                val n = stream.read(buffer, totalRead, chunkSize - totalRead)
                                if (n <= 0) break
                                totalRead += n
                            }
                            if (totalRead <= 0) {
                                runOnUiThread { result.success(ByteArray(0)) }
                            } else if (totalRead == chunkSize) {
                                runOnUiThread { result.success(buffer) }
                            } else {
                                runOnUiThread { result.success(buffer.copyOf(totalRead)) }
                            }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("read_stream_error", e.message, null) }
                        }
                    }
                }
                "closeContentStream" -> {
                    val streamId = call.argument<Int>("streamId") ?: -1
                    val stream = openStreams.remove(streamId)
                    ioPool.execute {
                        try {
                            stream?.close()
                        } catch (_: Exception) {
                        }
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        executor.execute {
            cleanStagingCache()
        }

        // Process cold-start intent
        intent?.let { incomingIntent ->
            processIntent(incomingIntent) { data ->
                if (data != null) {
                    runOnUiThread {
                        pendingSharedData = data
                        methodChannel?.invokeMethod("onSharedData", data)
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        processIntent(intent) { data ->
            if (data != null) {
                runOnUiThread {
                    methodChannel?.invokeMethod("onSharedData", data)
                }
            }
        }
    }

    private fun processIntent(intent: Intent, callback: (Map<String, Any?>?) -> Unit) {
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) {
            callback(null)
            return
        }

        executor.execute {
            try {
                val data = extractSharedData(intent)
                callback(data)
            } catch (e: Exception) {
                e.printStackTrace()
                callback(null)
            }
        }
    }

    private fun extractSharedData(intent: Intent): Map<String, Any?>? {
        val action = intent.action
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            ?: intent.getStringExtra(Intent.EXTRA_TEXT)

        val filesList = mutableListOf<Map<String, Any?>>()

        if (Intent.ACTION_SEND == action) {
            @Suppress("DEPRECATION")
            val uri = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }

            if (uri != null) {
                handleSendUri(uri)?.let { filesList.add(it) }
            } else if (intent.clipData != null && intent.clipData!!.itemCount > 0) {
                val clipUri = intent.clipData!!.getItemAt(0).uri
                if (clipUri != null) {
                    handleSendUri(clipUri)?.let { filesList.add(it) }
                }
            }
        } else if (Intent.ACTION_SEND_MULTIPLE == action) {
            @Suppress("DEPRECATION")
            val uris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM)
            }

            if (uris != null) {
                for (u in uris) {
                    handleSendUri(u)?.let { filesList.add(it) }
                }
            } else if (intent.clipData != null) {
                val clipData = intent.clipData!!
                for (i in 0 until clipData.itemCount) {
                    val u = clipData.getItemAt(i).uri
                    if (u != null) {
                        handleSendUri(u)?.let { filesList.add(it) }
                    }
                }
            }
        }

        if (filesList.isNotEmpty()) {
            return mapOf(
                "type" to "files",
                "files" to filesList,
                "text" to (text ?: "")
            )
        } else if (!text.isNullOrBlank()) {
            return mapOf(
                "type" to "text",
                "text" to text
            )
        }

        return null
    }

    private fun handleSendUri(uri: Uri): Map<String, Any?>? {
        try {
            var fileName = "shared_file_${System.currentTimeMillis()}"
            var fileSize = 0L
            var mimeType = contentResolver.getType(uri) ?: "application/octet-stream"

            if (uri.scheme == "file") {
                val file = File(uri.path ?: return null)
                if (file.exists()) {
                    return mapOf(
                        "path" to file.absolutePath,
                        "name" to file.name,
                        "size" to file.length(),
                        "mimeType" to mimeType
                    )
                }
            }

            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (cursor.moveToFirst()) {
                    if (nameIndex != -1 && !cursor.isNull(nameIndex)) {
                        val n = cursor.getString(nameIndex)
                        if (!n.isNullOrBlank()) {
                            fileName = n
                        }
                    }
                    if (sizeIndex != -1 && !cursor.isNull(sizeIndex)) {
                        fileSize = cursor.getLong(sizeIndex)
                    }
                }
            }

            if (!fileName.contains(".") && mimeType != "application/octet-stream") {
                val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
                if (!ext.isNullOrBlank()) {
                    fileName = "$fileName.$ext"
                }
            }

            if (fileSize <= 0L) {
                try {
                    contentResolver.openAssetFileDescriptor(uri, "r")?.use { afd ->
                        if (afd.length > 0) fileSize = afd.length
                    }
                } catch (_: Exception) {
                }
            }

            // Verify the content URI is readable directly; if so, pass the content:// URI
            // instead of copying gigabytes into cacheDir.
            var canStreamDirectly = false
            if (uri.scheme == "content") {
                try {
                    contentResolver.openInputStream(uri)?.use {
                        canStreamDirectly = true
                    }
                } catch (_: Exception) {
                }
            }

            if (canStreamDirectly) {
                return mapOf(
                    "path" to uri.toString(),
                    "name" to fileName,
                    "size" to fileSize,
                    "mimeType" to mimeType
                )
            }

            val stagingDir = File(cacheDir, "shared_staging")
            if (!stagingDir.exists()) {
                stagingDir.mkdirs()
            }

            val safeName = fileName.replace(Regex("[\\\\/:*?\"<>|]"), "_")
            var targetFile = File(stagingDir, safeName)
            if (targetFile.exists()) {
                targetFile = File(stagingDir, "${System.currentTimeMillis()}_$safeName")
            }

            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(targetFile).use { output ->
                    input.copyTo(output)
                }
            } ?: return null

            if (fileSize <= 0L && targetFile.exists()) {
                fileSize = targetFile.length()
            }

            return mapOf(
                "path" to targetFile.absolutePath,
                "name" to fileName,
                "size" to fileSize,
                "mimeType" to mimeType
            )
        } catch (e: Exception) {
            e.printStackTrace()
            return null
        }
    }

    private fun cleanStagingCache() {
        try {
            val stagingDir = File(cacheDir, "shared_staging")
            if (stagingDir.exists() && stagingDir.isDirectory) {
                val now = System.currentTimeMillis()
                val oneDayMs = 24 * 60 * 60 * 1000L
                stagingDir.listFiles()?.forEach { file ->
                    if (now - file.lastModified() > oneDayMs) {
                        file.delete()
                    }
                }
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }
}
