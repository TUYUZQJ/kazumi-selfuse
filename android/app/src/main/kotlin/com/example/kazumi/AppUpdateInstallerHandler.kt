package com.example.kazumi

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Handles Android APK installation via a dedicated FileProvider and guides
 * Android 8+ users through the "Install unknown apps" permission flow.
 */
class AppUpdateInstallerHandler(activity: Activity) : MethodChannel.MethodCallHandler {
    companion object {
        const val CHANNEL = "com.predidit.kazumi/app_update_installer"
        // Reserve 5303x to avoid colliding with DownloadDirectoryHandler (5301x)
        // and LocalMediaHandler (5302x).
        private const val UNKNOWN_SOURCES_REQUEST = 53030
        private const val APK_MIME_TYPE = "application/vnd.android.package-archive"
    }

    private var activity: Activity? = activity
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var isDisposed = false

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (isDisposed || activity == null) {
            result.error("ACTIVITY_CLOSED", "AppUpdateInstallerHandler has been disposed", null)
            return
        }
        when (call.method) {
            "canRequestPackageInstalls" -> {
                val currentActivity = activity
                if (currentActivity == null) {
                    result.error("ACTIVITY_CLOSED", "Activity is no longer available", null)
                } else {
                    result.success(canRequestPackageInstalls(currentActivity))
                }
            }
            "openUnknownSourcesSettings" -> openUnknownSourcesSettings(result)
            "installApk" -> installApk(call.argument<String>("filePath"), result)
            else -> result.notImplemented()
        }
    }

    private fun canRequestPackageInstalls(currentActivity: Activity): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            currentActivity.packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    @Suppress("DEPRECATION")
    private fun openUnknownSourcesSettings(result: MethodChannel.Result) {
        val currentActivity = activity
        if (isDisposed || currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity is no longer available", null)
            return
        }
        if (canRequestPackageInstalls(currentActivity)) {
            result.success(true)
            return
        }
        if (pendingPermissionResult != null) {
            result.error(
                "PERMISSION_BUSY",
                "Another unknown sources permission request is in progress",
                null
            )
            return
        }
        pendingPermissionResult = result
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val appSettings = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:${currentActivity.packageName}")
                )
                try {
                    currentActivity.startActivityForResult(appSettings, UNKNOWN_SOURCES_REQUEST)
                } catch (_: ActivityNotFoundException) {
                    currentActivity.startActivityForResult(
                        Intent(Settings.ACTION_SECURITY_SETTINGS),
                        UNKNOWN_SOURCES_REQUEST
                    )
                }
            } else {
                pendingPermissionResult = null
                result.success(true)
            }
        } catch (e: Exception) {
            pendingPermissionResult = null
            result.error(
                "SETTINGS_OPEN_FAILED",
                "Failed to open unknown sources settings: ${e.message}",
                null
            )
        }
    }

    private fun installApk(rawFilePath: String?, result: MethodChannel.Result) {
        val currentActivity = activity
        if (isDisposed || currentActivity == null) {
            result.error("ACTIVITY_CLOSED", "Activity is no longer available", null)
            return
        }
        val filePath = rawFilePath?.trim()
        if (filePath.isNullOrEmpty()) {
            result.error("FILE_NOT_FOUND", "APK file path is empty", null)
            return
        }
        try {
            val file = File(filePath)
            if (!file.exists() || !file.isFile) {
                result.error("FILE_NOT_FOUND", "APK file does not exist: $filePath", null)
                return
            }
            if (!canRequestPackageInstalls(currentActivity)) {
                result.error(
                    "PERMISSION_REQUIRED",
                    "Install unknown apps permission is not granted",
                    null
                )
                return
            }

            val authority = "${currentActivity.packageName}.update.fileprovider"
            val apkUri = FileProvider.getUriForFile(currentActivity, authority, file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(apkUri, APK_MIME_TYPE)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }

            // Best-effort explicit URI grants for resolved installers on older/OEM ROMs.
            // Do not gate startActivity on queryIntentActivities because Android 11+
            // package visibility may filter query results while startActivity still works.
            val resolveInfos = queryViewActivities(currentActivity.packageManager, intent)
            for (resolveInfo in resolveInfos) {
                val targetPackage = resolveInfo.activityInfo?.packageName ?: continue
                try {
                    currentActivity.grantUriPermission(
                        targetPackage,
                        apkUri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                    )
                } catch (_: Exception) {
                    // FLAG_GRANT_READ_URI_PERMISSION on the Intent still applies.
                }
            }

            currentActivity.startActivity(intent)
            result.success(true)
        } catch (e: ActivityNotFoundException) {
            result.error("NO_INSTALLER", "No APK installer activity found: ${e.message}", null)
        } catch (e: IllegalArgumentException) {
            result.error(
                "INSTALL_FAILED",
                "Failed to expose APK via FileProvider: ${e.message}",
                null
            )
        } catch (e: Exception) {
            result.error("INSTALL_FAILED", "Failed to launch APK installer: ${e.message}", null)
        }
    }

    @Suppress("DEPRECATION")
    private fun queryViewActivities(
        packageManager: PackageManager,
        intent: Intent
    ): List<ResolveInfo> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.queryIntentActivities(
                intent,
                PackageManager.ResolveInfoFlags.of(PackageManager.MATCH_DEFAULT_ONLY.toLong())
            )
        } else {
            packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != UNKNOWN_SOURCES_REQUEST) {
            return
        }
        val pending = pendingPermissionResult ?: return
        pendingPermissionResult = null
        val currentActivity = activity
        val granted = !isDisposed && currentActivity != null &&
            canRequestPackageInstalls(currentActivity)
        // Settings activities commonly return RESULT_CANCELED even after granting.
        pending.success(granted)
    }

    fun dispose() {
        isDisposed = true
        activity = null
        val pending = pendingPermissionResult
        pendingPermissionResult = null
        if (pending != null) {
            try {
                pending.success(false)
            } catch (_: Exception) {
                // Ignore if the Flutter binary messenger is already torn down.
            }
        }
    }
}
