package com.mediastudio.mediastudio

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import java.io.File
import java.util.Locale
import kotlin.math.abs

/**
 * Keeps the process alive (foreground service + partial wake lock) while a long
 * download/merge runs, owns the active yt-dlp job and the latest progress event
 * so activity teardown cannot kill a multi-hour download.
 */
class DownloadForegroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var title: String = "MediaStudio download"
    private var lastMessage: String = "Preparing download"
    private var lastPercent: Double = -1.0

    override fun onCreate() {
        super.onCreate()
        instance = this
        createChannel()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG).apply {
            setReferenceCounted(false)
            acquire()
        }
        // Satisfy the startForegroundService deadline even if the job fails fast.
        startForeground(NOTIFICATION_ID, buildNotification())
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        intent?.getStringExtra(EXTRA_TITLE)?.let { if (it.isNotBlank()) title = it }
        intent?.getStringExtra(EXTRA_MESSAGE)?.let { if (it.isNotBlank()) lastMessage = it }
        intent?.getDoubleExtra(EXTRA_PERCENT, lastPercent)?.let { lastPercent = it }
        applyCachedEvent()
        startForeground(NOTIFICATION_ID, buildNotification())
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /** API 34+: short-service time limit callback. */
    override fun onTimeout(startId: Int) {
        handleFgsTimeout(startId)
    }

    /** API 35+: dataSync/mediaProcessing six-hour limit callback. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        handleFgsTimeout(startId)
    }

    private fun handleFgsTimeout(startId: Int) {
        val processId = currentProcessId.orEmpty()
        cancelCurrentDownload()
        publishProgress(
            makeEvent(
                processId = processId,
                phase = "failed",
                percent = -1.0,
                message = "Download stopped: system time limit reached"
            )
        )
        stopSelf(startId)
    }

    override fun onDestroy() {
        if (currentProcessId != null) {
            cancelCurrentDownload()
        }
        if (wakeLock?.isHeld == true) wakeLock?.release()
        wakeLock = null
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun applyCachedEvent() {
        val event = latestEvent ?: return
        (event["percent"] as? Number)?.let { lastPercent = it.toDouble() }
        (event["message"] as? String)?.let { if (it.isNotBlank()) lastMessage = it }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "Downloads",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Download and merge progress"
                    setShowBadge(false)
                }
                nm.createNotificationChannel(channel)
            }
        }
    }

    private fun buildNotification(): Notification {
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(lastMessage)
            .setContentIntent(openApp)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
        if (lastPercent >= 0) {
            builder.setProgress(100, lastPercent.toInt().coerceIn(0, 100), false)
        } else {
            builder.setProgress(0, 0, true)
        }
        return builder.build()
    }

    private fun refresh() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification())
    }

    private fun updateNotification(percent: Double, message: String) {
        lastPercent = percent
        if (message.isNotBlank()) lastMessage = message
        try {
            refresh()
        } catch (_: Throwable) {
        }
    }

    companion object {
        private const val CHANNEL_ID = "mediastudio_downloads"
        private const val NOTIFICATION_ID = 7301
        private const val WAKE_LOCK_TAG = "MediaStudio:download"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_MESSAGE = "message"
        private const val EXTRA_PERCENT = "percent"

        @Volatile
        private var instance: DownloadForegroundService? = null

        private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

        @Volatile
        private var downloadDeferred: Deferred<String>? = null

        @Volatile
        private var currentProcessId: String? = null

        @Volatile
        private var latestEvent: Map<String, Any?>? = null

        @Volatile
        private var progressListener: ((Map<String, Any?>) -> Unit)? = null

        fun start(context: Context, title: String) {
            val intent = Intent(context, DownloadForegroundService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_MESSAGE, "Preparing download")
                putExtra(EXTRA_PERCENT, -1.0)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ContextCompat.startForegroundService(context, intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, DownloadForegroundService::class.java))
        }

        fun setProgressListener(listener: ((Map<String, Any?>) -> Unit)?) {
            progressListener = listener
        }

        fun clearProgressListener() {
            progressListener = null
        }

        fun latestProgressEvent(): Map<String, Any?>? = latestEvent

        fun isDownloadRunning(): Boolean = currentProcessId != null

        /** Starts the download inside the service; the returned Deferred survives activity death. */
        fun startDownload(
            context: Context,
            title: String,
            processId: String,
            url: String,
            formatSelector: String,
            outputTemplate: String,
            cookiesPath: String?,
            safeMode: Boolean,
            poToken: String? = null
        ): Deferred<String> {
            start(context, title)
            latestEvent = null
            currentProcessId = processId
            val appContext = context.applicationContext
            val deferred = serviceScope.async {
                try {
                    if (!App.ensureInitialized(appContext)) {
                        throw IllegalStateException(
                            App.initError ?: "yt-dlp engine is not ready yet."
                        )
                    }
                    App.awaitPendingUpdate()
                    val result = executeDownload(
                        appContext = appContext,
                        processId = processId,
                        url = url,
                        formatSelector = formatSelector,
                        outputTemplate = outputTemplate,
                        cookiesPath = cookiesPath,
                        safeMode = safeMode,
                        poToken = poToken
                    )
                    publishProgress(
                        makeEvent(
                            processId = processId,
                            phase = "completed",
                            percent = 100.0,
                            message = "Download complete"
                        )
                    )
                    result
                } catch (e: CancellationException) {
                    publishProgress(
                        makeEvent(
                            processId = processId,
                            phase = "failed",
                            percent = -1.0,
                            message = "Download stopped"
                        )
                    )
                    throw e
                } catch (e: Throwable) {
                    publishProgress(
                        makeEvent(
                            processId = processId,
                            phase = "failed",
                            percent = -1.0,
                            message = e.message ?: "Download failed"
                        )
                    )
                    throw e
                } finally {
                    if (currentProcessId == processId) currentProcessId = null
                    instance?.stopSelf()
                }
            }
            downloadDeferred = deferred
            return deferred
        }

        fun cancelCurrentDownload(): Boolean {
            val pid = currentProcessId
            if (pid != null) {
                try {
                    YoutubeDL.getInstance().destroyProcessById(pid)
                } catch (_: Throwable) {
                }
            }
            downloadDeferred?.cancel()
            downloadDeferred = null
            currentProcessId = null
            return pid != null
        }

        /** Notification-only update, used by the FFmpeg metadata cleaner. */
        fun update(percent: Double, message: String) {
            instance?.updateNotification(percent, message)
        }

        private fun publishProgress(event: Map<String, Any?>) {
            latestEvent = event
            val percent = (event["percent"] as? Number)?.toDouble() ?: -1.0
            val message = (event["message"] as? String).orEmpty()
            instance?.updateNotification(percent, message)
            try {
                progressListener?.invoke(event)
            } catch (_: Throwable) {
            }
        }

        private fun makeEvent(
            processId: String,
            phase: String,
            percent: Double,
            downloadedBytes: Long = 0L,
            totalBytes: Long = 0L,
            totalBytesEstimate: Long = 0L,
            speedBytesPerSec: Long = 0L,
            etaSeconds: Long = 0L,
            message: String = ""
        ): Map<String, Any?> = mapOf(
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

        fun normalizeYoutubeUrl(rawUrl: String): String {
            val trimmed = rawUrl.trim()
            val uri = try {
                android.net.Uri.parse(trimmed)
            } catch (_: Throwable) {
                return trimmed
            }
            val host = uri.host?.lowercase(Locale.US)?.removePrefix("www.") ?: return trimmed
            if (host != "youtube.com" && host != "m.youtube.com") return trimmed
            val segments = uri.pathSegments
            if (segments.size >= 2 && segments[0] == "live" && segments[1].isNotBlank()) {
                val builder = android.net.Uri.Builder()
                    .scheme("https")
                    .authority("www.youtube.com")
                    .path("watch")
                    .appendQueryParameter("v", segments[1])
                for (name in uri.queryParameterNames) {
                    if (name != "v") {
                        uri.getQueryParameter(name)?.let { value ->
                            builder.appendQueryParameter(name, value)
                        }
                    }
                }
                return builder.build().toString()
            }
            return trimmed
        }

        fun applyQuickJsOptions(request: YoutubeDLRequest) {
            try {
                val qjsPath = App.qjsExecutablePath
                if (!qjsPath.isNullOrBlank() && File(qjsPath).canExecute()) {
                    request.addOption("--js-runtimes", "quickjs:$qjsPath")
                    request.addOption("--remote-components", "ejs:github")
                }
            } catch (e: Throwable) {
                Log.w("MediaStudioYTDL", "QuickJS option skipped: ${e.message}")
            }
        }

        fun formatExtractorArgs(playerClient: String?, poToken: String?): String? {
            val parts = mutableListOf<String>()
            if (!playerClient.isNullOrBlank()) parts.add("player_client=$playerClient")
            if (!poToken.isNullOrBlank()) parts.add("po_token=web+$poToken")
            return if (parts.isEmpty()) null else "youtube:${parts.joinToString(";")}"
        }

        private fun buildRequest(
            url: String,
            formatSelector: String,
            outputTemplate: String,
            cookiesPath: String?,
            safeMode: Boolean,
            playerClient: String? = null,
            poToken: String? = null
        ): YoutubeDLRequest = YoutubeDLRequest(normalizeYoutubeUrl(url)).apply {
            addOption("-f", formatSelector)
            addOption("--merge-output-format", "mp4")
            addOption("-o", outputTemplate)
            addOption("--no-mtime")
            addOption("--no-playlist")
            addOption("--no-warnings")
            addOption("--force-ipv4")
            addOption("--source-address", "0.0.0.0")
            formatExtractorArgs(playerClient, poToken)?.let {
                addOption("--extractor-args", it)
            }
            applyQuickJsOptions(this)
            addOption("--newline")
            addOption("--progress")
            addOption("--concurrent-fragments", "4")
            addOption("--retries", "10")
            addOption("--fragment-retries", "10")
            addOption(
                "--progress-template",
                "download:MSPROG|%(progress.status)s|%(progress.downloaded_bytes)s|" +
                    "%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|" +
                    "%(progress.speed)s|%(progress.eta)s|%(info.format_id)s|" +
                    "%(progress.info_dict.vcodec)s|%(progress.info_dict.acodec)s|" +
                    "%(progress.fragment_index)s|%(progress.fragment_count)s"
            )
            addOption(
                "--progress-template",
                "postprocess:MSPOST|%(progress.postprocessor)s|%(progress.status)s"
            )
            if (safeMode) {
                addOption(
                    "--postprocessor-args",
                    "Merger+ffmpeg:-map_metadata -1 -map_chapters -1 -movflags +faststart"
                )
            }
            if (!cookiesPath.isNullOrBlank() && File(cookiesPath).exists()) {
                addOption("--cookies", cookiesPath)
            }
        }

        private fun isRetryableExtractionError(error: Throwable): Boolean {
            var current: Throwable? = error
            while (current != null) {
                val msg = current.message.orEmpty()
                if (msg.contains("403") ||
                    msg.contains("Forbidden", ignoreCase = true) ||
                    msg.contains("signature", ignoreCase = true) ||
                    msg.contains("nsig", ignoreCase = true) ||
                    msg.contains("ejs", ignoreCase = true)
                ) {
                    return true
                }
                current = current.cause
            }
            return false
        }

        private suspend fun executeDownload(
            appContext: Context,
            processId: String,
            url: String,
            formatSelector: String,
            outputTemplate: String,
            cookiesPath: String?,
            safeMode: Boolean,
            poToken: String? = null
        ): String {
            val normalizedUrl = normalizeYoutubeUrl(url)
            val primaryClient: String? = null
            val request = buildRequest(
                url = normalizedUrl,
                formatSelector = formatSelector,
                outputTemplate = outputTemplate,
                cookiesPath = cookiesPath,
                safeMode = safeMode,
                playerClient = primaryClient,
                poToken = poToken
            )

            val isMultiFormat = formatSelector.contains("+")
            var completedStreams = 0
            var lastFinishedFormatId: String? = null
            var mergeAnnounced = false
            var lastEmitMs = 0L
            var lastPercent = -1.0
            var lastPhase = ""

            fun emit(
                phase: String,
                percent: Double,
                downloaded: Long,
                total: Long,
                totalEst: Long,
                speed: Long,
                eta: Long,
                message: String,
                force: Boolean = false
            ) {
                val now = System.currentTimeMillis()
                val changedPhase = phase != lastPhase
                if (!force && !changedPhase &&
                    now - lastEmitMs < 300 && abs(percent - lastPercent) < 0.5
                ) {
                    return
                }
                lastEmitMs = now
                lastPercent = percent
                lastPhase = phase
                publishProgress(
                    makeEvent(
                        processId = processId,
                        phase = phase,
                        percent = percent,
                        downloadedBytes = downloaded,
                        totalBytes = total,
                        totalBytesEstimate = totalEst,
                        speedBytesPerSec = speed,
                        etaSeconds = eta,
                        message = message
                    )
                )
            }

            fun announceMerge() {
                if (mergeAnnounced) return
                mergeAnnounced = true
                emit(
                    phase = "mergingFFmpeg",
                    percent = -1.0,
                    downloaded = 0L,
                    total = 0L,
                    totalEst = 0L,
                    speed = 0L,
                    eta = 0L,
                    message = "Merging video & audio...",
                    force = true
                )
            }

            val callback: (Float, Long, String) -> Unit = { libProgress, _, line ->
                try {
                    if (line.contains("[info]") || line.contains("[Merger]")) {
                        Log.i("MediaStudioYTDL", "[dl] $line")
                    }
                    when {
                        line.contains("MSPOST|") -> {
                            val postProcessor =
                                line.substringAfter("MSPOST|").substringBefore("|").trim()
                            if (postProcessor.contains("Merger", true) ||
                                postProcessor.contains("ExtractAudio", true) ||
                                postProcessor.contains("Remuxer", true) ||
                                postProcessor.contains("Convertor", true)
                            ) {
                                announceMerge()
                            }
                        }

                        line.contains("MSPROG|") -> {
                            val fields = line.substringAfter("MSPROG|").split("|")
                            if (fields.size >= 9) {
                                val status = fields[0].trim()
                                val downloaded = fields[1].trim().toLongOrNull() ?: 0L
                                val total = fields[2].trim().toLongOrNull() ?: 0L
                                val totalEst = fields[3].trim().toLongOrNull() ?: 0L
                                val speed = fields[4].trim().toDoubleOrNull()?.toLong() ?: 0L
                                val eta = fields[5].trim().toLongOrNull() ?: 0L
                                val formatId = fields[6].trim()
                                val vcodec = fields[7].trim()
                                val acodec = fields[8].trim()
                                val fragIdx = fields.getOrNull(9)?.trim()?.toLongOrNull() ?: 0L
                                val fragCount = fields.getOrNull(10)?.trim()?.toLongOrNull() ?: 0L

                                val noVideo = vcodec.isEmpty() || vcodec == "none" || vcodec == "NA"
                                val hasAudio =
                                    acodec.isNotEmpty() && acodec != "none" && acodec != "NA"
                                val isAudio = if (isMultiFormat) {
                                    completedStreams >= 1
                                } else {
                                    noVideo && hasAudio
                                }

                                val effectiveTotal = if (total > 0L) total else totalEst
                                val percent = when {
                                    effectiveTotal > 65_536L ->
                                        (downloaded.toDouble() / effectiveTotal * 100.0)
                                            .coerceIn(0.0, 100.0)
                                    fragCount > 0L && fragIdx > 0L ->
                                        (fragIdx.toDouble() / fragCount * 100.0)
                                            .coerceIn(0.0, 99.9)
                                    effectiveTotal <= 0L && libProgress >= 0f && libProgress < 100f ->
                                        libProgress.toDouble()
                                    else -> -1.0
                                }
                                val displayTotal = if (effectiveTotal > 65_536L) effectiveTotal else 0L
                                val phase =
                                    if (isAudio) "downloadingAudio" else "downloadingVideo"
                                emit(
                                    phase = phase,
                                    percent = percent,
                                    downloaded = downloaded,
                                    total = displayTotal,
                                    totalEst = totalEst,
                                    speed = speed,
                                    eta = eta,
                                    message = formatDownloadMessage(
                                        phase, downloaded, displayTotal, percent, speed, eta
                                    )
                                )

                                if (status == "finished" && formatId.isNotEmpty() &&
                                    formatId != lastFinishedFormatId
                                ) {
                                    lastFinishedFormatId = formatId
                                    completedStreams += 1
                                    if (isMultiFormat && completedStreams >= 2) {
                                        announceMerge()
                                    }
                                }
                            }
                        }

                        line.contains("[Merger]") ||
                            line.contains("[ExtractAudio]") ||
                            line.contains("[VideoRemuxer]") ||
                            line.contains("[VideoConvertor]") -> announceMerge()
                    }
                } catch (_: Throwable) {
                }
            }

            val ytdlVer = try {
                YoutubeDL.getInstance().version(appContext)
            } catch (_: Throwable) {
                null
            }
            Log.i(
                "MediaStudioYTDL",
                "downloadVideo ytdlp=$ytdlVer qjs=${App.qjsExecutablePath} url=$normalizedUrl player_client=${primaryClient ?: "default"} format=$formatSelector"
            )
            try {
                YoutubeDL.getInstance().execute(request, processId, callback)
            } catch (e: Throwable) {
                if (e is CancellationException ||
                    !currentCoroutineContext().isActive ||
                    currentProcessId != processId
                ) {
                    throw e
                }
                Log.e(
                    "MediaStudioYTDL",
                    "downloadVideo failed url=$normalizedUrl player_client=${primaryClient ?: "default"} error=${e.message}",
                    e
                )
                val retryClient: String? = when {
                    App.isZipImportError(e) && App.healAndReinitYtDlp(appContext) -> primaryClient
                    isRetryableExtractionError(e) -> "android_vr,tv"
                    else -> throw e
                }
                completedStreams = 0
                lastFinishedFormatId = null
                mergeAnnounced = false
                emit(
                    phase = "downloadingVideo",
                    percent = 0.0,
                    downloaded = 0L,
                    total = 0L,
                    totalEst = 0L,
                    speed = 0L,
                    eta = 0L,
                    message = if (retryClient == primaryClient) {
                        "Repairing downloader and retrying..."
                    } else {
                        "Retrying with fallback YouTube client..."
                    },
                    force = true
                )
                Log.i(
                    "MediaStudioYTDL",
                    "downloadVideo retrying url=$normalizedUrl player_client=${retryClient ?: "default"}"
                )
                val retryRequest = buildRequest(
                    url = normalizedUrl,
                    formatSelector = formatSelector,
                    outputTemplate = outputTemplate,
                    cookiesPath = cookiesPath,
                    safeMode = safeMode,
                    playerClient = retryClient,
                    poToken = poToken
                )
                try {
                    YoutubeDL.getInstance().execute(retryRequest, processId, callback)
                } catch (retryErr: Throwable) {
                    Log.e(
                        "MediaStudioYTDL",
                        "downloadVideo retry failed url=$normalizedUrl player_client=${retryClient ?: "default"} error=${retryErr.message}",
                        retryErr
                    )
                    throw retryErr
                }
            }
            return "ok"
        }

        private fun formatDownloadMessage(
            phase: String,
            downloaded: Long,
            total: Long,
            percent: Double,
            speed: Long,
            eta: Long
        ): String {
            val label = when (phase) {
                "downloadingAudio" -> "Downloading audio"
                "downloadingVideo" -> "Downloading video"
                "mergingFFmpeg" -> "Merging video & audio..."
                "completed" -> "Download complete"
                else -> "Downloading"
            }
            if (total <= 0L) {
                if (downloaded <= 0L) {
                    return if (percent >= 0.0) {
                        "$label · ${String.format(Locale.US, "%.1f", percent)}%"
                    } else {
                        label
                    }
                }
                val parts = StringBuilder(formatHumanBytes(downloaded))
                if (percent >= 0.0) {
                    parts.append(" (")
                    parts.append(String.format(Locale.US, "%.1f", percent))
                    parts.append("%)")
                }
                if (speed > 0L) {
                    parts.append("  ·  ")
                    parts.append(formatHumanBytes(speed))
                    parts.append("/s")
                }
                if (eta > 0L) {
                    parts.append("  ·  ETA ")
                    parts.append(formatEta(eta))
                }
                return "$label · $parts"
            }
            val pctText = String.format(Locale.US, "%.1f", percent)
            val parts = StringBuilder()
            parts.append(formatHumanBytes(downloaded))
            parts.append(" / ")
            parts.append(formatHumanBytes(total))
            parts.append(" (")
            parts.append(pctText)
            parts.append("%)")
            if (speed > 0L) {
                parts.append("  ·  ")
                parts.append(formatHumanBytes(speed))
                parts.append("/s")
            }
            if (eta > 0L) {
                parts.append("  ·  ETA ")
                parts.append(formatEta(eta))
            }
            return "$label · $parts"
        }

        private fun formatHumanBytes(bytes: Long): String {
            if (bytes <= 0L) return "0 B"
            val units = arrayOf("B", "KB", "MB", "GB", "TB")
            var value = bytes.toDouble()
            var index = 0
            while (value >= 1024 && index < units.size - 1) {
                value /= 1024
                index++
            }
            val text = when {
                index <= 1 -> String.format(Locale.US, "%.0f", value)
                index == 2 -> String.format(Locale.US, if (value >= 10) "%.0f" else "%.1f", value)
                else -> String.format(Locale.US, "%.2f", value)
            }
            return "$text ${units[index]}"
        }

        private fun formatEta(seconds: Long): String {
            if (seconds < 60) return "${seconds}s"
            val minutes = seconds / 60
            val secs = seconds % 60
            if (minutes < 60) {
                return "${minutes}m ${secs.toString().padStart(2, '0')}s"
            }
            val hours = minutes / 60
            val remMinutes = minutes % 60
            return "${hours}h ${remMinutes.toString().padStart(2, '0')}m"
        }
    }
}
