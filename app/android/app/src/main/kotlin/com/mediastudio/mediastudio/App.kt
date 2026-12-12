package com.mediastudio.mediastudio

import android.app.Application
import android.content.Context
import android.system.Os
import android.util.Log
import com.yausername.aria2c.Aria2c
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLException
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.zip.ZipInputStream

class App : Application() {
    enum class InitState { NOT_STARTED, INITIALIZING, READY, FAILED }

    companion object {
        @Volatile
        var initState: InitState = InitState.NOT_STARTED
            private set

        @Volatile
        var isAria2cInitialized: Boolean = false
            private set

        @Volatile
        var qjsExecutablePath: String? = null
            private set

        @Volatile
        var initError: String? = null
            private set

        val isInitialized: Boolean
            get() = initState == InitState.READY

        private const val PREFS_NAME = "mediastudio_ytdl_prefs"
        private const val KEY_LAST_YTDLP_UPDATE_MS = "last_ytdlp_update_ms"
        private const val YTDLP_UPDATE_INTERVAL_MS = 24L * 60L * 60L * 1000L
        private const val MIN_YTDLP_VERSION = "2026.11.23"

        private val initLock = Any()
        private val updateLock = Any()
        private val readyLatch = CountDownLatch(1)
        @Volatile
        private var updateLatch: CountDownLatch? = null

        /** Starts initialization on a background thread so the UI never blocks. */
        fun startAsync(context: Context) {
            Thread({ ensureInitialized(context.applicationContext) }, "mediastudio-init").start()
        }

        /**
         * Idempotent and thread-safe. Blocks the caller until the one-time
         * youtubedl-android/FFmpeg init finishes, and returns true when ready.
         */
        fun ensureInitialized(context: Context): Boolean {
            synchronized(initLock) {
                if (initState == InitState.READY) return true
                if (initState == InitState.FAILED) return false

                initState = InitState.INITIALIZING
                initError = null
                try {
                    verifyOrCleanYtDlpZipapp(context)
                    YoutubeDL.getInstance().init(context)
                    FFmpeg.getInstance().init(context)
                    try {
                        Aria2c.getInstance().init(context)
                        isAria2cInitialized = true
                        Log.i("MediaStudioApp", "Initialized aria2c multi-connection downloader.")
                    } catch (e: Throwable) {
                        isAria2cInitialized = false
                        Log.w("MediaStudioApp", "aria2c init skipped: ${e.message}")
                    }
                    initQjsRuntime(context)
                    initState = InitState.READY
                    Log.i("MediaStudioApp", "Initialized youtubedl-android and bundled FFmpeg.")
                    startSafeYtDlpUpdateIfNeeded(context.applicationContext)
                    return true
                } catch (e: YoutubeDLException) {
                    initState = InitState.FAILED
                    initError = e.message ?: "Failed to initialize native youtubedl-android."
                    Log.e("MediaStudioApp", "Failed to initialize youtubedl-android", e)
                    return false
                } catch (e: Throwable) {
                    initState = InitState.FAILED
                    initError = e.message ?: "Unexpected native initialization error."
                    Log.e("MediaStudioApp", "Unexpected init error", e)
                    return false
                } finally {
                    readyLatch.countDown()
                }
            }
        }

        /**
         * Runs a non-blocking, serialized yt-dlp update if the bundled version is older
         * than MIN_YTDLP_VERSION or >24h since the last check. Callers must await
         * [awaitPendingUpdate] before invoking YoutubeDL.execute to prevent zipapp races.
         */
        private fun startSafeYtDlpUpdateIfNeeded(appContext: Context) {
            val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val currentVer = try {
                YoutubeDL.getInstance().version(appContext)?.trim().orEmpty()
            } catch (_: Throwable) {
                ""
            }
            val needsMinVersion = currentVer.isEmpty() || currentVer < MIN_YTDLP_VERSION
            val lastUpdate = prefs.getLong(KEY_LAST_YTDLP_UPDATE_MS, 0L)
            val stale = System.currentTimeMillis() - lastUpdate >= YTDLP_UPDATE_INTERVAL_MS
            if (!needsMinVersion && !stale) return

            val latch = CountDownLatch(1)
            synchronized(updateLock) {
                if (updateLatch != null) return
                updateLatch = latch
            }

            Thread({
                try {
                    synchronized(updateLock) {
                        Log.i("MediaStudioYTDL", "Updating yt-dlp from '$currentVer' (min=$MIN_YTDLP_VERSION)...")
                        val status = try {
                            YoutubeDL.getInstance().updateYoutubeDL(
                                appContext,
                                YoutubeDL.UpdateChannel._STABLE
                            )
                        } catch (_: Throwable) {
                            YoutubeDL.getInstance().updateYoutubeDL(
                                appContext,
                                YoutubeDL.UpdateChannel._NIGHTLY
                            )
                        }
                        verifyOrCleanYtDlpZipapp(appContext)
                        if (!File(appContext.noBackupFilesDir, "youtubedl-android/yt-dlp/yt-dlp").exists()) {
                            reinitYtDlpForce(appContext)
                        }
                        val newVer = try {
                            YoutubeDL.getInstance().version(appContext)
                        } catch (_: Throwable) {
                            null
                        }
                        prefs.edit().putLong(KEY_LAST_YTDLP_UPDATE_MS, System.currentTimeMillis()).apply()
                        Log.i("MediaStudioYTDL", "yt-dlp update finished: status=$status version=$newVer")
                    }
                } catch (e: Throwable) {
                    Log.w("MediaStudioYTDL", "Safe yt-dlp update skipped: ${e.message}")
                    verifyOrCleanYtDlpZipapp(appContext)
                    try {
                        if (!File(appContext.noBackupFilesDir, "youtubedl-android/yt-dlp/yt-dlp").exists()) {
                            reinitYtDlpForce(appContext)
                        }
                    } catch (_: Throwable) {
                    }
                } finally {
                    synchronized(updateLock) {
                        if (updateLatch === latch) updateLatch = null
                    }
                    latch.countDown()
                }
            }, "mediastudio-ytdl-update").start()
        }

        /** Runs a manual yt-dlp update under [updateLock] and verifies zipapp integrity. */
        fun runExclusiveUpdate(context: Context, channel: YoutubeDL.UpdateChannel): YoutubeDL.UpdateStatus? {
            val appContext = context.applicationContext
            synchronized(updateLock) {
                return try {
                    val status = YoutubeDL.getInstance().updateYoutubeDL(appContext, channel)
                    verifyOrCleanYtDlpZipapp(appContext)
                    if (!File(appContext.noBackupFilesDir, "youtubedl-android/yt-dlp/yt-dlp").exists()) {
                        reinitYtDlpForce(appContext)
                    }
                    appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                        .edit()
                        .putLong(KEY_LAST_YTDLP_UPDATE_MS, System.currentTimeMillis())
                        .apply()
                    status
                } catch (e: Throwable) {
                    verifyOrCleanYtDlpZipapp(appContext)
                    throw e
                }
            }
        }

        /** Waits up to [timeoutMs] for any in-flight startup yt-dlp update to complete. */
        fun awaitPendingUpdate(timeoutMs: Long = 25_000L) {
            val latch = synchronized(updateLock) { updateLatch } ?: return
            try {
                latch.await(timeoutMs, TimeUnit.MILLISECONDS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }

        /**
         * Locates or extracts an ARM64 QuickJS (`qjs`) binary for yt-dlp EJS solving.
         * Checks jniLibs (`libqjs.so`) first, then `assets/qjs` -> `noBackupFilesDir/quickjs/qjs`.
         */
        private fun initQjsRuntime(context: Context) {
            try {
                val nativeLib = File(context.applicationInfo.nativeLibraryDir, "libqjs.so")
                if (nativeLib.exists() && nativeLib.length() > 0L) {
                    if (!nativeLib.canExecute()) {
                        nativeLib.setExecutable(true, false)
                    }
                    qjsExecutablePath = nativeLib.absolutePath
                    Log.i("MediaStudioYTDL", "QuickJS runtime ready (jniLibs): $qjsExecutablePath")
                    return
                }

                val targetDir = File(context.noBackupFilesDir, "quickjs")
                val targetBin = File(targetDir, "qjs")
                try {
                    context.assets.open("qjs").use { input ->
                        if (!targetDir.exists()) targetDir.mkdirs()
                        targetBin.outputStream().use { output ->
                            input.copyTo(output)
                        }
                    }
                    try {
                        Os.chmod(targetBin.absolutePath, 493) // 0755
                    } catch (_: Throwable) {
                        targetBin.setExecutable(true, false)
                    }
                    if (targetBin.exists() && targetBin.length() > 0L) {
                        qjsExecutablePath = targetBin.absolutePath
                        Log.i("MediaStudioYTDL", "QuickJS runtime ready (assets): $qjsExecutablePath")
                        return
                    }
                } catch (_: Throwable) {
                    // assets/qjs not bundled
                }

                qjsExecutablePath = null
                Log.i(
                    "MediaStudioYTDL",
                    "QuickJS binary not bundled (place libqjs.so in jniLibs/arm64-v8a or qjs in assets); EJS runtime disabled."
                )
            } catch (e: Throwable) {
                qjsExecutablePath = null
                Log.w("MediaStudioYTDL", "QuickJS init skipped: ${e.message}")
            }
        }

        /**
         * Verifies the extracted yt-dlp zipapp binary before init; deletes the
         * yt-dlp directory if truncated or unreadable so YoutubeDL.init re-extracts it.
         * Handles Python zipapps that prepend a `#!/usr/bin/env python3` shebang before PK\x03\x04.
         */
        private fun isValidPythonZipapp(file: File): Boolean {
            if (!file.exists() || file.length() < 100_000L) return false
            val head = ByteArray(512)
            val headLen = file.inputStream().use { it.read(head) }
            if (headLen < 4) return false

            var zipStart = -1
            for (i in 0..(headLen - 4)) {
                if (head[i] == 0x50.toByte() &&
                    head[i + 1] == 0x4B.toByte() &&
                    head[i + 2] == 0x03.toByte() &&
                    head[i + 3] == 0x04.toByte()
                ) {
                    zipStart = i
                    break
                }
            }
            if (zipStart < 0) return false
            if (zipStart > 0 && !(head[0] == 0x23.toByte() && head[1] == 0x21.toByte())) {
                return false
            }

            val tailSize = minOf(file.length(), 66_000L).toInt()
            val tail = ByteArray(tailSize)
            RandomAccessFile(file, "r").use { raf ->
                raf.seek(file.length() - tailSize)
                raf.readFully(tail)
            }
            var hasEocd = false
            for (i in (tailSize - 4) downTo 0) {
                if (tail[i] == 0x50.toByte() &&
                    tail[i + 1] == 0x4B.toByte() &&
                    tail[i + 2] == 0x05.toByte() &&
                    tail[i + 3] == 0x06.toByte()
                ) {
                    hasEocd = true
                    break
                }
            }
            if (!hasEocd) return false

            file.inputStream().use { input ->
                var remaining = zipStart.toLong()
                while (remaining > 0) {
                    val skipped = input.skip(remaining)
                    if (skipped <= 0) break
                    remaining -= skipped
                }
                ZipInputStream(input).use { zis ->
                    return zis.nextEntry != null
                }
            }
        }

        private fun reinitYtDlpForce(appContext: Context) {
            val ytdl = YoutubeDL.getInstance()
            try {
                val field = ytdl::class.java.getDeclaredField("initialized")
                field.isAccessible = true
                field.setBoolean(ytdl, false)
            } catch (_: Throwable) {
            }
            ytdl.init(appContext)
        }

        private fun verifyOrCleanYtDlpZipapp(context: Context) {
            val ytDlpDir = File(context.noBackupFilesDir, "youtubedl-android/yt-dlp")
            val ytDlpBin = File(ytDlpDir, "yt-dlp")
            if (!ytDlpBin.exists()) return

            var valid = false
            try {
                valid = isValidPythonZipapp(ytDlpBin)
            } catch (e: Throwable) {
                Log.w("MediaStudioYTDL", "Corrupted yt-dlp zipapp detected: ${e.message}")
                valid = false
            }

            if (!valid) {
                Log.w("MediaStudioYTDL", "Deleting corrupted yt-dlp directory: ${ytDlpDir.absolutePath}")
                ytDlpDir.deleteRecursively()
            }
        }

        fun isZipImportError(error: Throwable): Boolean {
            var current: Throwable? = error
            while (current != null) {
                val msg = current.message.orEmpty()
                if (msg.contains("ZipImportError", ignoreCase = true) ||
                    msg.contains("bad local file header", ignoreCase = true)
                ) {
                    return true
                }
                current = current.cause
            }
            return false
        }

        /** Deletes corrupted yt-dlp binary and re-runs YoutubeDL.init under initLock. */
        fun healAndReinitYtDlp(context: Context): Boolean {
            synchronized(initLock) {
                val appContext = context.applicationContext
                val ytDlpDir = File(appContext.noBackupFilesDir, "youtubedl-android/yt-dlp")
                Log.w("MediaStudioYTDL", "Self-healing yt-dlp zipapp: deleting ${ytDlpDir.absolutePath}")
                ytDlpDir.deleteRecursively()
                return try {
                    reinitYtDlpForce(appContext)
                    initState = InitState.READY
                    initError = null
                    Log.i("MediaStudioYTDL", "Self-healed yt-dlp zipapp successfully.")
                    true
                } catch (e: Throwable) {
                    Log.e("MediaStudioYTDL", "Failed to self-heal yt-dlp zipapp", e)
                    false
                }
            }
        }

        /** Waits (bounded) for initialization started by another thread. */
        fun awaitReady(timeoutMs: Long): Boolean {
            if (initState == InitState.READY) return true
            if (initState == InitState.FAILED) return false
            return try {
                readyLatch.await(timeoutMs, TimeUnit.MILLISECONDS) && initState == InitState.READY
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                false
            }
        }

        fun statusMap(): Map<String, Any?> = mapOf(
            "available" to isInitialized,
            "state" to initState.name.lowercase(),
            "aria2c" to isAria2cInitialized,
            "qjs" to (qjsExecutablePath != null),
            "error" to initError
        )
    }

    override fun onCreate() {
        super.onCreate()
        startAsync(this)
    }
}
