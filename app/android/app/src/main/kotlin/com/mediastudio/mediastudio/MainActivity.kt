package com.mediastudio.mediastudio

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.BufferedReader
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import java.util.regex.Pattern
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private val ytdlChannelName = "com.mediastudio.app/ytdl"
    private val ytdlProgressChannelName = "com.mediastudio.app/ytdl_progress"
    private val storageChannelName = "com.mediastudio.app/storage"
    private val sharedLinksChannelName = "com.mediastudio.app/shared_links"

    private var progressSink: EventChannel.EventSink? = null
    private var sharedLinksSink: EventChannel.EventSink? = null
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationPermission: CompletableDeferred<Boolean>? = null
    private var sharedTextInitial: String? = null
    private var activeProcessId: String? = null
    private val activeFetchCount = AtomicInteger(0)
    private val activeFFmpegProcesses = ConcurrentHashMap<String, Process>()

    companion object {
        private const val REQUEST_PICK_VIDEO = 9401
        private const val REQUEST_STORAGE_PERMISSIONS = 9402
        private const val REQUEST_NOTIFICATIONS = 9403
        private val DURATION_REGEX = Pattern.compile("Duration:\\s*(\\d+):(\\d+):(\\d+\\.\\d+)")
        private val TIME_REGEX = Pattern.compile("time=(\\d+):(\\d+):(\\d+\\.\\d+)")
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        extractSharedText(intent, pushLive = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        extractSharedText(intent, pushLive = true)
    }

    private fun extractSharedText(intent: Intent?, pushLive: Boolean) {
        if (intent?.action == Intent.ACTION_SEND && intent.type == "text/plain") {
            val text = intent.getStringExtra(Intent.EXTRA_TEXT)
            if (!text.isNullOrBlank()) {
                if (pushLive && sharedLinksSink != null) {
                    runOnUiThread { sharedLinksSink?.success(text) }
                } else {
                    sharedTextInitial = text
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensurePluginsRegistered(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, ytdlProgressChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    progressSink = events
                    DownloadForegroundService.setProgressListener { event ->
                        runOnUiThread {
                            try {
                                progressSink?.success(event)
                            } catch (_: Throwable) {
                            }
                        }
                    }
                    DownloadForegroundService.latestProgressEvent()?.let { cached ->
                        try {
                            events?.success(cached)
                        } catch (_: Throwable) {
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    progressSink = null
                    DownloadForegroundService.clearProgressListener()
                }
            })

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, sharedLinksChannelName)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sharedLinksSink = events
                }

                override fun onCancel(arguments: Any?) {
                    sharedLinksSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ytdlChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> {
                        result.success(App.statusMap())
                    }

                    "ensureReady" -> {
                        scope.launch {
                            withContext(Dispatchers.IO) {
                                App.ensureInitialized(applicationContext)
                            }
                            result.success(App.statusMap())
                        }
                    }

                    "startDownloadService" -> {
                        val title = call.argument<String>("title")?.takeIf { it.isNotBlank() }
                            ?: "MediaStudio download"
                        try {
                            DownloadForegroundService.start(applicationContext, title)
                            result.success(true)
                        } catch (e: Throwable) {
                            result.error("SERVICE_ERROR", e.message ?: "Failed to start download service", null)
                        }
                    }

                    "stopDownloadService" -> {
                        DownloadForegroundService.stop(applicationContext)
                        result.success(true)
                    }

                    "getVersion" -> {
                        scope.launch {
                            val ver = withContext(Dispatchers.IO) {
                                try {
                                    YoutubeDL.getInstance().version(applicationContext)
                                } catch (e: Throwable) {
                                    null
                                }
                            }
                            result.success(ver)
                        }
                    }

                    "updateYoutubeDL" -> {
                        if (activeFetchCount.get() > 0 ||
                            activeProcessId != null ||
                            DownloadForegroundService.isDownloadRunning()
                        ) {
                            result.error(
                                "UPDATE_BUSY",
                                "Cannot update yt-dlp while a video fetch or download is active.",
                                null
                            )
                            return@setMethodCallHandler
                        }
                        val channelName = call.argument<String>("channel") ?: "stable"
                        scope.launch {
                            try {
                                val status = withContext(Dispatchers.IO) {
                                    val channel = if (channelName == "nightly") {
                                        YoutubeDL.UpdateChannel._NIGHTLY
                                    } else {
                                        YoutubeDL.UpdateChannel._STABLE
                                    }
                                    App.runExclusiveUpdate(applicationContext, channel)
                                }
                                result.success(status?.name ?: "DONE")
                            } catch (e: Throwable) {
                                result.error("UPDATE_ERROR", e.message ?: "Failed to update yt-dlp", null)
                            }
                        }
                    }

                    "getVideoInfo" -> {
                        val url = call.argument<String>("url")
                        val cookiesPath = call.argument<String>("cookiesPath")
                        val poToken = call.argument<String>("poToken")
                        if (url.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "URL is required", null)
                            return@setMethodCallHandler
                        }
                        val normalizedUrl = DownloadForegroundService.normalizeYoutubeUrl(url)
                        scope.launch {
                            activeFetchCount.incrementAndGet()
                            try {
                                val json = withContext(Dispatchers.IO) {
                                    if (!App.ensureInitialized(applicationContext)) {
                                        throw IllegalStateException(
                                            App.initError ?: "yt-dlp engine is not ready yet."
                                        )
                                    }
                                    App.awaitPendingUpdate()
                                    fun buildInfoRequest(playerClient: String?): YoutubeDLRequest =
                                        YoutubeDLRequest(normalizedUrl).apply {
                                            addOption("--dump-single-json")
                                            addOption("--no-playlist")
                                            addOption("--no-warnings")
                                            addOption("--socket-timeout", "15")
                                            addOption("--retries", "3")
                                            addOption("--force-ipv4")
                                            addOption("--source-address", "0.0.0.0")
                                            DownloadForegroundService.formatExtractorArgs(
                                                playerClient,
                                                poToken
                                            )?.let { addOption("--extractor-args", it) }
                                            DownloadForegroundService.applyQuickJsOptions(this)
                                            if (!cookiesPath.isNullOrBlank() && File(cookiesPath).exists()) {
                                                addOption("--cookies", cookiesPath)
                                            }
                                        }
                                    val ytdlVer = try {
                                        YoutubeDL.getInstance().version(applicationContext)
                                    } catch (_: Throwable) {
                                        null
                                    }
                                    Log.i(
                                        "MediaStudioYTDL",
                                        "getVideoInfo ytdlp=$ytdlVer qjs=${App.qjsExecutablePath} url=$normalizedUrl player_client=default"
                                    )
                                    val response = try {
                                        YoutubeDL.getInstance().execute(buildInfoRequest(null))
                                    } catch (e: Throwable) {
                                        if (App.isZipImportError(e) &&
                                            App.healAndReinitYtDlp(applicationContext)
                                        ) {
                                            YoutubeDL.getInstance().execute(buildInfoRequest(null))
                                        } else {
                                            Log.w("MediaStudioYTDL", "getVideoInfo default failed, retrying fallback clients: ${e.message}")
                                            YoutubeDL.getInstance().execute(buildInfoRequest("android_vr,tv"))
                                        }
                                    }
                                    response.out
                                }
                                if (json.isNullOrBlank()) {
                                    Log.e(
                                        "MediaStudioYTDL",
                                        "getVideoInfo empty response url=$normalizedUrl"
                                    )
                                    result.error("YTDL_INFO_ERROR", "Empty response from yt-dlp", null)
                                } else {
                                    result.success(json)
                                }
                            } catch (e: Throwable) {
                                Log.e(
                                    "MediaStudioYTDL",
                                    "getVideoInfo failed url=$normalizedUrl error=${e.message}",
                                    e
                                )
                                result.error("YTDL_INFO_ERROR", e.message ?: "Failed to inspect video", null)
                            } finally {
                                activeFetchCount.decrementAndGet()
                            }
                        }
                    }

                    "downloadVideo" -> {
                        val url = call.argument<String>("url")
                        val formatSelector = call.argument<String>("formatSelector")
                        val outputTemplate = call.argument<String>("outputTemplate")
                        val cookiesPath = call.argument<String>("cookiesPath")
                        val poToken = call.argument<String>("poToken")
                        val processId = call.argument<String>("processId") ?: "ytdl_${System.currentTimeMillis()}"
                        val title = call.argument<String>("title")?.takeIf { it.isNotBlank() }
                            ?: "MediaStudio download"
                        val safeMode = call.argument<Boolean>("safeMode") ?: false

                        if (url.isNullOrBlank() || formatSelector.isNullOrBlank() || outputTemplate.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "url, formatSelector, and outputTemplate are required", null)
                            return@setMethodCallHandler
                        }

                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                            !Environment.isExternalStorageManager()
                        ) {
                            emitProgress(
                                processId = processId,
                                phase = "failed",
                                percent = -1.0,
                                message = "All Files Access is required to save videos to Download/MediaStudio."
                            )
                            result.error(
                                "STORAGE_PERMISSION",
                                "All Files Access is required to save videos to Download/MediaStudio. Enable it in Settings and try again.",
                                null
                            )
                            return@setMethodCallHandler
                        }

                        activeProcessId = processId
                        scope.launch {
                            try {
                                ensureNotificationPermission()
                                val deferred = DownloadForegroundService.startDownload(
                                    context = applicationContext,
                                    title = title,
                                    processId = processId,
                                    url = url,
                                    formatSelector = formatSelector,
                                    outputTemplate = outputTemplate,
                                    cookiesPath = cookiesPath,
                                    safeMode = safeMode,
                                    poToken = poToken
                                )
                                val out = deferred.await()
                                activeProcessId = null
                                result.success(out)
                            } catch (e: CancellationException) {
                                activeProcessId = null
                                result.error("YTDL_CANCELLED", "Download cancelled.", null)
                            } catch (e: Throwable) {
                                activeProcessId = null
                                result.error(
                                    "YTDL_DOWNLOAD_ERROR",
                                    e.message ?: "Download failed",
                                    null
                                )
                            }
                        }
                    }

                    "cancelDownload" -> {
                        val processId = call.argument<String>("processId") ?: activeProcessId
                        var killed = DownloadForegroundService.cancelCurrentDownload()
                        if (!processId.isNullOrBlank()) {
                            if (!killed) {
                                killed = try {
                                    YoutubeDL.getInstance().destroyProcessById(processId)
                                } catch (_: Throwable) {
                                    false
                                }
                            }
                            activeFFmpegProcesses.remove(processId)?.destroyForcibly()
                        }
                        activeProcessId = null
                        result.success(killed)
                    }

                    "runBundledFFmpeg" -> {
                        val args = call.argument<List<String>>("args")
                        val processId = call.argument<String>("processId") ?: "ff_${System.currentTimeMillis()}"
                        val totalDurationMs = call.argument<Number>("totalDurationMs")?.toDouble() ?: 0.0
                        if (args.isNullOrEmpty()) {
                            result.error("INVALID_ARGS", "FFmpeg args are required", null)
                            return@setMethodCallHandler
                        }
                        scope.launch {
                            try {
                                val exitCode = withContext(Dispatchers.IO) {
                                    executeBundledFFmpeg(args, processId, totalDurationMs)
                                }
                                result.success(exitCode)
                            } catch (e: Throwable) {
                                result.error("FFMPEG_ERROR", e.message ?: "FFmpeg execution failed", null)
                            }
                        }
                    }

                    "cancelFFmpeg" -> {
                        val processId = call.argument<String>("processId")
                        if (!processId.isNullOrBlank()) {
                            activeFFmpegProcesses.remove(processId)?.destroyForcibly()
                        } else {
                            activeFFmpegProcesses.values.forEach { it.destroyForcibly() }
                            activeFFmpegProcesses.clear()
                        }
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, storageChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeSharedText" -> {
                        val value = sharedTextInitial
                        sharedTextInitial = null
                        result.success(value)
                    }

                    "ensureStoragePermission" -> {
                        ensureStoragePermission(result)
                    }

                    "pickVideoZeroCopy" -> {
                        if (pendingPickResult != null) {
                            result.error("PICKER_BUSY", "File picker is already open", null)
                            return@setMethodCallHandler
                        }
                        pendingPickResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf(
                                    "video/mp4",
                                    "video/quicktime",
                                    "video/x-matroska",
                                    "video/webm",
                                    "video/*"
                                )
                            )
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        startActivityForResult(intent, REQUEST_PICK_VIDEO)
                    }

                    "stageUriToTemp" -> {
                        val uriStr = call.argument<String>("uri")
                        val name = call.argument<String>("name") ?: "input_video.mp4"
                        if (uriStr.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "uri required", null)
                            return@setMethodCallHandler
                        }
                        scope.launch {
                            try {
                                val path = withContext(Dispatchers.IO) {
                                    val tempFile = File(cacheDir, "stage_${System.currentTimeMillis()}_$name")
                                    contentResolver.openInputStream(Uri.parse(uriStr))?.use { input ->
                                        FileOutputStream(tempFile).use { output ->
                                            input.copyTo(output, 1024 * 1024)
                                        }
                                    } ?: throw IllegalStateException("Cannot open URI stream")
                                    tempFile.absolutePath
                                }
                                result.success(path)
                            } catch (e: Throwable) {
                                result.error("STAGE_ERROR", e.message ?: "Failed to read selected URI", null)
                            }
                        }
                    }

                    "getDownloadsDir" -> {
                        val dir = resolveOutputDirectory()
                        result.success(dir.absolutePath)
                    }

                    "getWorkDirectory" -> {
                        val outDir = resolveOutputDirectory()
                        val tmpDir = File(outDir, ".tmp")
                        try {
                            if (!tmpDir.exists()) tmpDir.mkdirs()
                        } catch (_: Throwable) {
                        }
                        val requiresAllFilesAccess = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
                        val hasAllFilesAccess = if (requiresAllFilesAccess) {
                            Environment.isExternalStorageManager()
                        } else {
                            true
                        }
                        result.success(
                            mapOf(
                                "outputDir" to outDir.absolutePath,
                                "tmpDir" to tmpDir.absolutePath,
                                "requiresAllFilesAccess" to requiresAllFilesAccess,
                                "hasAllFilesAccess" to hasAllFilesAccess
                            )
                        )
                    }

                    "getFreeSpace" -> {
                        val path = call.argument<String>("path")
                        try {
                            val target = if (!path.isNullOrBlank()) File(path) else resolveOutputDirectory()
                            val stat = StatFs(target.absolutePath)
                            result.success(stat.availableBytes)
                        } catch (e: Throwable) {
                            result.error("STAT_ERROR", e.message ?: "Failed to read free space", null)
                        }
                    }

                    "getAppPaths" -> {
                        result.success(
                            mapOf(
                                "cache" to cacheDir.absolutePath,
                                "files" to filesDir.absolutePath,
                                "externalFiles" to (getExternalFilesDir(null)?.absolutePath
                                    ?: filesDir.absolutePath)
                            )
                        )
                    }

                    "scanMediaFile" -> {
                        val path = call.argument<String>("path")
                        if (!path.isNullOrBlank()) {
                            MediaScannerConnection.scanFile(
                                applicationContext,
                                arrayOf(path),
                                arrayOf("video/mp4"),
                                null
                            )
                        }
                        result.success(true)
                    }

                    "hasManageStoragePermission" -> {
                        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            Environment.isExternalStorageManager()
                        } else {
                            ContextCompat.checkSelfPermission(
                                this,
                                Manifest.permission.WRITE_EXTERNAL_STORAGE
                            ) == PackageManager.PERMISSION_GRANTED
                        }
                        result.success(granted)
                    }

                    "requestManageStoragePermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && !Environment.isExternalStorageManager()) {
                            try {
                                val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                                    data = Uri.parse("package:$packageName")
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Throwable) {
                                val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                startActivity(fallback)
                                result.success(true)
                            }
                        } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                            ensureStoragePermission(result)
                        } else {
                            result.success(true)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun executeBundledFFmpeg(
        args: List<String>,
        processId: String,
        initialDurationMs: Double
    ): Map<String, Any> {
        val ffmpegBin = File(applicationInfo.nativeLibraryDir, "libffmpeg.so")
        if (!ffmpegBin.exists()) {
            throw IllegalStateException("Bundled libffmpeg.so not found at ${ffmpegBin.absolutePath}")
        }

        val packagesRoot = File(File(noBackupFilesDir, "youtubedl-android"), "packages")
        val libDirs = listOf(
            File(packagesRoot, "ffmpeg/usr/lib").absolutePath,
            File(packagesRoot, "python/usr/lib").absolutePath,
            File(packagesRoot, "aria2c/usr/lib").absolutePath
        ).filter { File(it).exists() }

        val cmd = mutableListOf(ffmpegBin.absolutePath)
        cmd.addAll(args)

        val pb = ProcessBuilder(cmd)
        pb.redirectErrorStream(true)
        if (libDirs.isNotEmpty()) {
            val existingLd = pb.environment()["LD_LIBRARY_PATH"]
            val combinedLd = (libDirs + listOfNotNull(existingLd)).joinToString(":")
            pb.environment()["LD_LIBRARY_PATH"] = combinedLd
        }
        pb.environment()["TMPDIR"] = cacheDir.absolutePath

        val process = pb.start()
        activeFFmpegProcesses[processId] = process

        val tailLines = ArrayDeque<String>()
        var detectedDurationMs = initialDurationMs
        var lastProgressEmitMs = 0L
        var lastPct = -1.0

        try {
            BufferedReader(InputStreamReader(process.inputStream)).use { reader ->
                var line: String?
                while (reader.readLine().also { line = it } != null) {
                    val raw = line ?: continue
                    if (tailLines.size >= 12) tailLines.removeFirst()
                    tailLines.addLast(raw)

                    if (detectedDurationMs <= 0) {
                        val dMatch = DURATION_REGEX.matcher(raw)
                        if (dMatch.find()) {
                            detectedDurationMs = parseTimeToMs(
                                dMatch.group(1)!!,
                                dMatch.group(2)!!,
                                dMatch.group(3)!!
                            )
                        }
                    }

                    val tMatch = TIME_REGEX.matcher(raw)
                    if (tMatch.find() && detectedDurationMs > 0) {
                        val currentMs = parseTimeToMs(
                            tMatch.group(1)!!,
                            tMatch.group(2)!!,
                            tMatch.group(3)!!
                        )
                        val pct = ((currentMs / detectedDurationMs) * 100.0).coerceIn(1.0, 99.0)
                        val now = System.currentTimeMillis()
                        if (now - lastProgressEmitMs >= 300 || abs(pct - lastPct) >= 0.5) {
                            lastProgressEmitMs = now
                            lastPct = pct
                            emitProgress(
                                processId = processId,
                                phase = "mergingFFmpeg",
                                percent = pct,
                                message = "Merging video & audio..."
                            )
                        }
                    }
                }
            }
            val code = process.waitFor()
            return mapOf(
                "exitCode" to code,
                "logs" to tailLines.joinToString(" | ")
            )
        } finally {
            activeFFmpegProcesses.remove(processId)
        }
    }

    private fun parseTimeToMs(h: String, m: String, s: String): Double {
        val hours = h.toDoubleOrNull() ?: 0.0
        val mins = m.toDoubleOrNull() ?: 0.0
        val secs = s.toDoubleOrNull() ?: 0.0
        return ((hours * 3600.0) + (mins * 60.0) + secs) * 1000.0
    }

    private fun emitProgress(
        processId: String,
        phase: String,
        percent: Double,
        downloadedBytes: Long = 0L,
        totalBytes: Long = 0L,
        totalBytesEstimate: Long = 0L,
        speedBytesPerSec: Long = 0L,
        etaSeconds: Long = 0L,
        message: String = ""
    ) {
        runOnUiThread {
            try {
                progressSink?.success(
                    mapOf(
                        "processId" to processId,
                        "phase" to phase,
                        "percent" to percent,
                        "downloadedBytes" to downloadedBytes,
                        "totalBytes" to totalBytes,
                        "totalBytesEstimate" to totalBytesEstimate,
                        "speedBytesPerSec" to speedBytesPerSec,
                        "etaSeconds" to etaSeconds,
                        "message" to message
                    )
                )
            } catch (_: Throwable) {
            }
        }
        DownloadForegroundService.update(percent, message)
    }

    private fun ensureStoragePermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_MEDIA_VIDEO
            ) == PackageManager.PERMISSION_GRANTED
            if (granted) {
                result.success(true)
            } else {
                pendingPermissionResult = result
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.READ_MEDIA_VIDEO),
                    REQUEST_STORAGE_PERMISSIONS
                )
            }
        } else if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.Q) {
            val granted = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.WRITE_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
            if (granted) {
                result.success(true)
            } else {
                pendingPermissionResult = result
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(
                        Manifest.permission.READ_EXTERNAL_STORAGE,
                        Manifest.permission.WRITE_EXTERNAL_STORAGE
                    ),
                    REQUEST_STORAGE_PERMISSIONS
                )
            }
        } else {
            result.success(true)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_STORAGE_PERMISSIONS) {
            val cb = pendingPermissionResult
            pendingPermissionResult = null
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            cb?.success(granted)
        } else if (requestCode == REQUEST_NOTIFICATIONS) {
            val cb = pendingNotificationPermission
            pendingNotificationPermission = null
            val granted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            cb?.complete(granted)
        }
    }

    private suspend fun ensureNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val deferred = CompletableDeferred<Boolean>()
        pendingNotificationPermission?.complete(false)
        pendingNotificationPermission = deferred
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_NOTIFICATIONS
        )
        withTimeoutOrNull(15_000L) { deferred.await() }
        if (pendingNotificationPermission === deferred) {
            pendingNotificationPermission = null
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_PICK_VIDEO) {
            val callback = pendingPickResult
            pendingPickResult = null
            if (callback == null) return

            if (resultCode != Activity.RESULT_OK || data?.data == null) {
                callback.success(null)
                return
            }

            val uri = data.data!!
            try {
                contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: SecurityException) {
            }

            var displayName = "video.mp4"
            var sizeBytes: Long = 0L

            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0) {
                        displayName = cursor.getString(nameIdx) ?: displayName
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        sizeBytes = cursor.getLong(sizeIdx)
                    }
                }
            }

            val resolvedPath = tryResolveRealPath(uri)
            if (sizeBytes <= 0L && resolvedPath != null) {
                val file = File(resolvedPath)
                if (file.exists()) {
                    sizeBytes = file.length()
                }
            }

            callback.success(
                mapOf(
                    "uri" to uri.toString(),
                    "name" to displayName,
                    "size" to sizeBytes,
                    "realPath" to resolvedPath
                )
            )
        }
    }

    private fun tryResolveRealPath(uri: Uri): String? {
        if ("file".equals(uri.scheme, ignoreCase = true)) {
            return uri.path
        }
        try {
            if (DocumentsContract.isDocumentUri(this, uri)) {
                val docId = DocumentsContract.getDocumentId(uri)
                when (uri.authority) {
                    "com.android.externalstorage.documents" -> {
                        val split = docId.split(":")
                        if (split.size >= 2 && "primary".equals(split[0], ignoreCase = true)) {
                            val candidate = File(Environment.getExternalStorageDirectory(), split[1])
                            if (candidate.exists() && candidate.canRead()) {
                                return candidate.absolutePath
                            }
                        }
                    }
                    "com.android.providers.downloads.documents" -> {
                        if (docId.startsWith("raw:")) {
                            val rawPath = docId.removePrefix("raw:")
                            val candidate = File(rawPath)
                            if (candidate.exists() && candidate.canRead()) {
                                return candidate.absolutePath
                            }
                        }
                    }
                    "com.android.providers.media.documents" -> {
                        val split = docId.split(":")
                        if (split.size >= 2) {
                            val contentUri = when (split[0]) {
                                "video" -> MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                                "image" -> MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                                "audio" -> MediaStore.Audio.Media.EXTERNAL_CONTENT_URI
                                else -> null
                            }
                            if (contentUri != null) {
                                val dataPath = queryMediaStoreData(contentUri, "_id=?", arrayOf(split[1]))
                                if (dataPath != null) return dataPath
                            }
                        }
                    }
                }
            }
            if ("content".equals(uri.scheme, ignoreCase = true)) {
                val dataPath = queryMediaStoreData(uri, null, null)
                if (dataPath != null) return dataPath
            }
        } catch (_: Throwable) {
        }
        return null
    }

    private fun queryMediaStoreData(uri: Uri, selection: String?, args: Array<String>?): String? {
        try {
            contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), selection, args, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(MediaStore.MediaColumns.DATA)
                    if (idx >= 0) {
                        val path = cursor.getString(idx)
                        if (!path.isNullOrBlank()) {
                            val f = File(path)
                            if (f.exists() && f.canRead()) return f.absolutePath
                        }
                    }
                }
            }
        } catch (_: Throwable) {
        }
        return null
    }

    private fun resolveOutputDirectory(): File {
        val publicDownloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val mediaStudioDownloads = File(publicDownloads, "MediaStudio")
        try {
            if (!mediaStudioDownloads.exists()) {
                mediaStudioDownloads.mkdirs()
            }
            if (mediaStudioDownloads.exists() && mediaStudioDownloads.canWrite()) {
                return mediaStudioDownloads
            }
        } catch (_: Throwable) {
        }
        val appMovies = getExternalFilesDir(Environment.DIRECTORY_MOVIES) ?: filesDir
        val fallback = File(appMovies, "MediaStudio")
        if (!fallback.exists()) {
            fallback.mkdirs()
        }
        return fallback
    }

    private fun ensurePluginsRegistered(flutterEngine: FlutterEngine) {
        val candidates: List<Pair<Class<out FlutterPlugin>, () -> FlutterPlugin>> = listOf(
            com.mr.flutter.plugin.filepicker.FilePickerPlugin::class.java to {
                com.mr.flutter.plugin.filepicker.FilePickerPlugin()
            },
            studio.midoridesign.gal.GalPlugin::class.java to {
                studio.midoridesign.gal.GalPlugin()
            },
            io.flutter.plugins.pathprovider.PathProviderPlugin::class.java to {
                io.flutter.plugins.pathprovider.PathProviderPlugin()
            },
            dev.fluttercommunity.plus.share.SharePlusPlugin::class.java to {
                dev.fluttercommunity.plus.share.SharePlusPlugin()
            },
            io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin::class.java to {
                io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin()
            }
        )
        for ((clazz, factory) in candidates) {
            try {
                if (!flutterEngine.plugins.has(clazz)) {
                    flutterEngine.plugins.add(factory())
                }
            } catch (t: Throwable) {
                Log.w("MediaStudioYTDL", "Plugin skipped for ${clazz.simpleName}: ${t.message}")
            }
        }
    }

    override fun onDestroy() {
        activeFFmpegProcesses.values.forEach { it.destroyForcibly() }
        activeFFmpegProcesses.clear()
        pendingNotificationPermission?.complete(false)
        pendingNotificationPermission = null
        try {
            pendingPermissionResult?.success(false)
        } catch (_: Throwable) {
        }
        pendingPermissionResult = null
        DownloadForegroundService.clearProgressListener()
        progressSink = null
        // Do NOT stop DownloadForegroundService: the download job must survive
        // activity destruction so multi-hour downloads can finish.
        scope.cancel()
        super.onDestroy()
    }
}
