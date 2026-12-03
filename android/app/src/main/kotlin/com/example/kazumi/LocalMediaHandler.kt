package com.example.kazumi

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Handles Android local video/subtitle picking, direct storage path resolution,
 * subtitle caching for SAF URIs, accessibility checks, and storage access grants.
 */
class LocalMediaHandler(activity: Activity) : MethodChannel.MethodCallHandler {
    private class SubtitleTooLargeException(message: String) : IOException(message)

    companion object {
        const val CHANNEL = "com.predidit.kazumi/local_media"
        private const val VIDEO_PICK_REQUEST = 53020
        private const val SUBTITLE_PICK_REQUEST = 53021
        private const val ACCESS_REQUEST = 53022
        private const val EXTERNAL_DOCUMENTS = "com.android.externalstorage.documents"
        private const val SUBTITLE_CACHE_DIR = "local_subtitles"
        private const val DEFAULT_VIDEO_NAME = "video"
        private const val DEFAULT_SUBTITLE_NAME = "subtitle.ass"
        private const val MAX_SUBTITLE_BYTES = 32L * 1024L * 1024L
        private const val COPY_BUFFER_SIZE = 16 * 1024
        private val ALLOWED_SUBTITLE_EXTENSIONS = setOf(
            "ass",
            "srt",
            "ssa",
            "vtt",
            "sub",
            "idx",
            "smi",
            "lrc"
        )
        private val ALLOWED_SUBTITLE_MIME_TYPES = setOf(
            "application/x-subrip",
            "application/x-ass",
            "application/x-ssa",
            "application/ttml+xml",
            "application/smil+xml",
            "application/vtt"
        )

        private fun checkMediaAccessible(
            appContext: Context,
            uri: String,
            filePath: String?
        ): Boolean {
            if (!filePath.isNullOrEmpty()) {
                val readable = try {
                    File(filePath).let { it.exists() && it.isFile && it.canRead() }
                } catch (_: Exception) {
                    false
                }
                if (readable) return true
            }
            if (uri.isEmpty()) return false
            if (uri.startsWith("content://")) {
                return try {
                    appContext.contentResolver.openAssetFileDescriptor(Uri.parse(uri), "r")
                        ?.use { true } ?: false
                } catch (_: Exception) {
                    false
                }
            }
            return try {
                val targetPath = if (uri.startsWith("file://")) {
                    Uri.parse(uri).path ?: return false
                } else {
                    uri
                }
                File(targetPath).let { it.exists() && it.isFile && it.canRead() }
            } catch (_: Exception) {
                false
            }
        }

        private fun copySubtitleToCache(
            appContext: Context,
            uri: Uri,
            displayName: String
        ): File {
            val cacheSubDir = File(appContext.cacheDir, SUBTITLE_CACHE_DIR)
            if (!cacheSubDir.exists() && !cacheSubDir.mkdirs()) {
                throw IOException("Failed to create subtitle cache directory")
            }
            val prefix = sha256Prefix(uri.toString())
            val safeName = sanitizeFileName(displayName)
            val targetFile = File(cacheSubDir, "${prefix}_$safeName")
            if (!contains(cacheSubDir, targetFile)) {
                throw SecurityException("Invalid subtitle cache destination")
            }
            val tempFile = File(cacheSubDir, "${targetFile.name}.${System.nanoTime()}.tmp")
            if (!contains(cacheSubDir, tempFile)) {
                throw SecurityException("Invalid subtitle temporary destination")
            }
            val inputStream = appContext.contentResolver.openInputStream(uri)
                ?: throw IOException("Unable to open selected subtitle stream")

            var committed = false
            try {
                inputStream.use { input ->
                    tempFile.outputStream().use { output ->
                        val buffer = ByteArray(COPY_BUFFER_SIZE)
                        var totalBytes = 0L
                        while (true) {
                            if (Thread.currentThread().isInterrupted) {
                                throw IOException("Subtitle copy cancelled")
                            }
                            val read = input.read(buffer)
                            if (read < 0) break
                            if (read == 0) continue
                            totalBytes += read
                            if (totalBytes > MAX_SUBTITLE_BYTES) {
                                throw SubtitleTooLargeException(
                                    "Subtitle file exceeds 32 MB limit"
                                )
                            }
                            output.write(buffer, 0, read)
                        }
                        output.flush()
                    }
                }
                replaceFileAtomically(tempFile, targetFile)
                committed = true
                return targetFile.canonicalFile
            } finally {
                if (!committed && tempFile.exists()) {
                    tempFile.delete()
                }
            }
        }

        private fun replaceFileAtomically(tempFile: File, targetFile: File) {
            if (tempFile.renameTo(targetFile)) {
                return
            }
            if (targetFile.exists() && !targetFile.delete()) {
                throw IOException("Failed to replace existing cached subtitle")
            }
            if (!tempFile.renameTo(targetFile)) {
                throw IOException("Failed to commit cached subtitle file")
            }
        }

        private fun extractExtension(name: String): String {
            val trimmed = name.trim()
            val dotIndex = trimmed.lastIndexOf('.')
            if (dotIndex <= 0 || dotIndex == trimmed.lastIndex) return ""
            return trimmed.substring(dotIndex + 1).lowercase()
        }

        private fun isSupportedSubtitle(
            context: Context,
            uri: Uri,
            displayName: String,
            resolvedFile: File?
        ): Boolean {
            val ext = extractExtension(displayName).ifEmpty {
                resolvedFile?.name?.let { extractExtension(it) }.orEmpty()
            }
            if (ext.isNotEmpty()) {
                return ext in ALLOWED_SUBTITLE_EXTENSIONS
            }
            val mimeType = try {
                context.contentResolver.getType(uri)
                    ?.substringBefore(';')
                    ?.trim()
                    ?.lowercase()
            } catch (_: Exception) {
                null
            }
            if (mimeType.isNullOrEmpty()) {
                return false
            }
            return mimeType.startsWith("text/") || mimeType in ALLOWED_SUBTITLE_MIME_TYPES
        }

        private fun sha256Prefix(input: String, length: Int = 16): String {
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(input.toByteArray(Charsets.UTF_8))
            return digest.joinToString("") { byte ->
                (byte.toInt() and 0xff).toString(16).padStart(2, '0')
            }.take(length)
        }

        private fun sanitizeFileName(rawName: String): String {
            var sanitized = rawName
                .replace('\\', '_')
                .replace('/', '_')
                .replace(Regex("\\.{2,}"), "_")
                .replace(Regex("[\\x00-\\x1F\\x7F:*?\"<>|]"), "_")
                .trim()
                .trimStart('.')
            if (sanitized.isEmpty()) {
                sanitized = DEFAULT_SUBTITLE_NAME
            }
            if (sanitized.length > 120) {
                val dotIndex = sanitized.lastIndexOf('.')
                val ext = if (dotIndex > 0 && sanitized.length - dotIndex <= 12) {
                    sanitized.substring(dotIndex)
                } else {
                    ""
                }
                val stem = sanitized.substring(0, (120 - ext.length).coerceAtLeast(1))
                sanitized = stem + ext
            }
            return sanitized
        }

        private fun contains(root: File, target: File): Boolean {
            val rootPath = root.canonicalPath
            val targetPath = target.canonicalPath
            return targetPath == rootPath || targetPath.startsWith(rootPath + File.separator)
        }
    }

    private var activity: Activity? = activity
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    private var videoResult: MethodChannel.Result? = null
    private var subtitleResult: MethodChannel.Result? = null
    private var accessResult: MethodChannel.Result? = null
    private var pendingCopyResult: MethodChannel.Result? = null
    @Volatile
    private var isDisposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (isDisposed || activity == null) {
            result.error("ACTIVITY_CLOSED", "LocalMediaHandler has been disposed", null)
            return
        }
        when (call.method) {
            "pickVideo" -> pickVideo(result)
            "pickSubtitle" -> pickSubtitle(result)
            "checkMediaAccessible" -> {
                val uri = call.argument<String>("uri") ?: ""
                val filePath = call.argument<String>("filePath")
                checkMediaAccessibleAsync(uri, filePath, result)
            }
            "hasStorageAccess" -> result.success(hasStorageAccess())
            "requestStorageAccess" -> requestStorageAccess(result)
            else -> result.notImplemented()
        }
    }

    private fun isBusy(result: MethodChannel.Result): Boolean {
        if (videoResult == null &&
            subtitleResult == null &&
            accessResult == null &&
            pendingCopyResult == null
        ) {
            return false
        }
        result.error("LOCAL_MEDIA_BUSY", "Another local media request is in progress", null)
        return true
    }

    private fun hasStorageAccess(): Boolean {
        val currentActivity = activity ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            ContextCompat.checkSelfPermission(
                currentActivity,
                Manifest.permission.READ_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    @Suppress("DEPRECATION")
    private fun requestStorageAccess(result: MethodChannel.Result) {
        if (isBusy(result)) return
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity is no longer available", null)
            return
        }
        if (hasStorageAccess()) {
            result.success(true)
            return
        }
        accessResult = result
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val appSettings = Intent(
                    Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                    Uri.parse("package:${currentActivity.packageName}")
                )
                try {
                    currentActivity.startActivityForResult(appSettings, ACCESS_REQUEST)
                } catch (_: ActivityNotFoundException) {
                    currentActivity.startActivityForResult(
                        Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION),
                        ACCESS_REQUEST
                    )
                }
            } else {
                ActivityCompat.requestPermissions(
                    currentActivity,
                    arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE),
                    ACCESS_REQUEST
                )
            }
        } catch (e: Exception) {
            accessResult = null
            result.error(
                "STORAGE_ACCESS_FAILED",
                "Failed to open storage access settings: ${e.message}",
                null
            )
        }
    }

    @Suppress("DEPRECATION")
    private fun pickVideo(result: MethodChannel.Result) {
        if (isBusy(result)) return
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity is no longer available", null)
            return
        }
        videoResult = result
        try {
            // Use */* so OEM document pickers never gray out .ts/.m2ts/.mkv containers.
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                )
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            currentActivity.startActivityForResult(intent, VIDEO_PICK_REQUEST)
        } catch (e: Exception) {
            videoResult = null
            result.error("VIDEO_PICKER_FAILED", "Failed to open video picker: ${e.message}", null)
        }
    }

    @Suppress("DEPRECATION")
    private fun pickSubtitle(result: MethodChannel.Result) {
        if (isBusy(result)) return
        val currentActivity = activity
        if (currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity is no longer available", null)
            return
        }
        subtitleResult = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            currentActivity.startActivityForResult(intent, SUBTITLE_PICK_REQUEST)
        } catch (e: Exception) {
            subtitleResult = null
            result.error(
                "SUBTITLE_PICKER_FAILED",
                "Failed to open subtitle picker: ${e.message}",
                null
            )
        }
    }

    private fun checkMediaAccessibleAsync(
        uri: String,
        filePath: String?,
        result: MethodChannel.Result
    ) {
        if (uri.isEmpty() && filePath.isNullOrEmpty()) {
            result.success(false)
            return
        }
        val currentActivity = activity
        if (isDisposed || currentActivity == null) {
            result.success(false)
            return
        }
        val appContext = currentActivity.applicationContext
        try {
            ioExecutor.execute {
                val accessible = if (isDisposed) {
                    false
                } else {
                    checkMediaAccessible(appContext, uri, filePath)
                }
                mainHandler.post {
                    if (isDisposed) return@post
                    result.success(accessible)
                }
            }
        } catch (_: Exception) {
            if (!isDisposed) {
                result.success(false)
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        when (requestCode) {
            ACCESS_REQUEST -> finishAccessRequest()
            VIDEO_PICK_REQUEST -> handleVideoPickResult(resultCode, data)
            SUBTITLE_PICK_REQUEST -> handleSubtitlePickResult(resultCode, data)
        }
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode == ACCESS_REQUEST) finishAccessRequest()
    }

    private fun finishAccessRequest() {
        val result = accessResult ?: return
        accessResult = null
        // Settings activities commonly return RESULT_CANCELED even after a grant.
        result.success(hasStorageAccess())
    }

    private fun handleVideoPickResult(resultCode: Int, data: Intent?) {
        val result = videoResult ?: return
        videoResult = null
        if (resultCode != Activity.RESULT_OK) {
            result.success(null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.success(null)
            return
        }
        val currentActivity = activity
        if (isDisposed || currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity destroyed during video selection", null)
            return
        }
        val appContext = currentActivity.applicationContext
        try {
            try {
                appContext.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION
                )
            } catch (_: Exception) {
                // Some document providers do not grant persistable permissions.
            }
            val resolvedFile = resolveDocumentFile(appContext, uri)
            val resolvedPath = resolvedFile?.canonicalPath
            val displayName = queryDisplayName(
                appContext,
                uri,
                resolvedFile?.name ?: DEFAULT_VIDEO_NAME
            )
            result.success(
                mapOf(
                    "uri" to (resolvedPath ?: uri.toString()),
                    "title" to displayName,
                    "filePath" to resolvedPath,
                    "isContentUri" to (resolvedPath == null)
                )
            )
        } catch (e: Exception) {
            result.error(
                "VIDEO_RESOLVE_FAILED",
                "Failed to resolve selected video: ${e.message}",
                null
            )
        }
    }

    private fun handleSubtitlePickResult(resultCode: Int, data: Intent?) {
        val result = subtitleResult ?: return
        subtitleResult = null
        if (resultCode != Activity.RESULT_OK) {
            result.success(null)
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.success(null)
            return
        }
        val currentActivity = activity
        if (isDisposed || currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity destroyed during subtitle selection", null)
            return
        }
        val appContext = currentActivity.applicationContext
        try {
            val resolvedFile = resolveDocumentFile(appContext, uri)
            val rawDisplayName = queryDisplayName(
                appContext,
                uri,
                resolvedFile?.name ?: ""
            )
            val displayNameForError = rawDisplayName.ifEmpty {
                uri.lastPathSegment ?: uri.toString()
            }
            if (!isSupportedSubtitle(appContext, uri, rawDisplayName, resolvedFile)) {
                result.error(
                    "INVALID_SUBTITLE",
                    "Unsupported subtitle file: $displayNameForError",
                    null
                )
                return
            }
            val displayName = rawDisplayName.ifEmpty { DEFAULT_SUBTITLE_NAME }

            val reportedSize = if (resolvedFile != null) {
                resolvedFile.length()
            } else {
                queryFileSize(appContext, uri)
            }
            if (reportedSize != null && reportedSize > MAX_SUBTITLE_BYTES) {
                result.error(
                    "SUBTITLE_TOO_LARGE",
                    "Subtitle file exceeds 32 MB limit",
                    null
                )
                return
            }

            if (resolvedFile != null) {
                val usablePath = resolvedFile.canonicalPath
                result.success(
                    mapOf(
                        "uri" to usablePath,
                        "title" to displayName,
                        "filePath" to usablePath,
                        "isContentUri" to false
                    )
                )
                return
            }

            pendingCopyResult = result
            ioExecutor.execute {
                try {
                    val cachedFile = copySubtitleToCache(appContext, uri, displayName)
                    val usablePath = cachedFile.canonicalPath
                    mainHandler.post {
                        if (isDisposed || pendingCopyResult !== result) return@post
                        pendingCopyResult = null
                        result.success(
                            mapOf(
                                "uri" to usablePath,
                                "title" to displayName,
                                "filePath" to usablePath,
                                "isContentUri" to false
                            )
                        )
                    }
                } catch (e: SubtitleTooLargeException) {
                    mainHandler.post {
                        if (isDisposed || pendingCopyResult !== result) return@post
                        pendingCopyResult = null
                        result.error(
                            "SUBTITLE_TOO_LARGE",
                            e.message ?: "Subtitle file exceeds 32 MB limit",
                            null
                        )
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        if (isDisposed || pendingCopyResult !== result) return@post
                        pendingCopyResult = null
                        result.error(
                            "SUBTITLE_CACHE_FAILED",
                            "Failed to copy selected subtitle: ${e.message}",
                            null
                        )
                    }
                }
            }
        } catch (e: Exception) {
            pendingCopyResult = null
            result.error(
                "SUBTITLE_RESOLVE_FAILED",
                "Failed to resolve selected subtitle: ${e.message}",
                null
            )
        }
    }

    private fun queryDisplayName(context: Context, uri: Uri, fallback: String): String {
        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) {
                        val name = cursor.getString(index)
                        if (!name.isNullOrBlank()) {
                            return name
                        }
                    }
                }
            }
        } catch (_: Exception) {
            // Fall through to lastPathSegment fallback.
        }
        val segment = uri.lastPathSegment
            ?.substringAfterLast('/')
            ?.substringAfterLast(':')
            ?.trim()
        return if (!segment.isNullOrEmpty()) segment else fallback
    }

    private fun queryFileSize(context: Context, uri: Uri): Long? {
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.SIZE),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (index >= 0 && !cursor.isNull(index)) {
                        val size = cursor.getLong(index)
                        if (size >= 0L) size else null
                    } else {
                        null
                    }
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun storageRoots(context: Context): List<Pair<String, File>> {
        val primary = Environment.getExternalStorageDirectory()
        val roots = mutableListOf(
            "primary" to primary,
            "home" to File(primary, Environment.DIRECTORY_DOCUMENTS)
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val manager = context.getSystemService(StorageManager::class.java)
            manager?.storageVolumes?.forEach { volume ->
                val id = volume.uuid
                val directory = volume.directory
                if (id != null && directory != null) roots.add(id to directory)
            }
        } else {
            // getExternalFilesDirs exposes mounted removable volumes on older APIs.
            context.getExternalFilesDirs(null).filterNotNull().forEach { directory ->
                val rootPath = directory.absolutePath.substringBefore("/Android/data/")
                val root = File(rootPath)
                if (rootPath != directory.absolutePath && root.name != "0") {
                    roots.add(root.name to root)
                }
            }
        }
        return roots
    }

    private fun resolveDocumentFile(context: Context, uri: Uri): File? {
        if (uri.scheme == "file") {
            val file = uri.path?.let { File(it) } ?: return null
            return try {
                if (file.exists() && file.isFile && file.canRead()) file.canonicalFile else null
            } catch (_: Exception) {
                null
            }
        }
        if (uri.scheme != "content" ||
            uri.authority != EXTERNAL_DOCUMENTS ||
            !DocumentsContract.isDocumentUri(context, uri)
        ) {
            return null
        }
        return try {
            val documentId = DocumentsContract.getDocumentId(uri)
            val separator = documentId.indexOf(':')
            if (separator < 0) return null
            val volumeId = documentId.substring(0, separator)
            val relPath = documentId.substring(separator + 1)
            if (relPath.isEmpty()) return null
            val root = storageRoots(context)
                .firstOrNull { it.first.equals(volumeId, ignoreCase = true) }
                ?.second
                ?: return null
            val file = File(root, relPath)
            if (contains(root, file) && file.exists() && file.isFile && file.canRead()) {
                file.canonicalFile
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    fun dispose() {
        isDisposed = true
        activity = null
        videoResult?.error("ACTIVITY_CLOSED", "Activity destroyed during video selection", null)
        subtitleResult?.error("ACTIVITY_CLOSED", "Activity destroyed during subtitle selection", null)
        accessResult?.error("ACTIVITY_CLOSED", "Activity destroyed during storage access request", null)
        pendingCopyResult?.error("ACTIVITY_CLOSED", "Activity destroyed during subtitle copy", null)
        videoResult = null
        subtitleResult = null
        accessResult = null
        pendingCopyResult = null
        ioExecutor.shutdownNow()
    }
}
