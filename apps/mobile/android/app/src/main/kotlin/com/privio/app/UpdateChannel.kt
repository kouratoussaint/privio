package com.privio.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Lot 6.4 : canal « privio/update » — mises à jour dans l'application.
 *
 * - « abi » : APK adapté au processeur (« arm64 » ou « 32bits »), null si aucun ;
 * - « canInstall » : Privio a-t-il l'accord « Installer des applis inconnues » ?
 * - « openInstallSettings » : ouvre ce réglage pour Privio ;
 * - « install » : remet l'APK téléchargé (dossier privé, vérifié par Dart) à l'installateur
 *   d'Android, qui affiche sa confirmation et vérifie lui-même que la signature est celle de
 *   la version installée.
 * - Lot 6.6 : « enqueue », « query », « remove », « takeReadyTap » (voir UpdateDownloads).
 */
class UpdateChannel(private val activity: Activity) {
    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "privio/update").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "abi" -> result.success(
                        when {
                            Build.SUPPORTED_ABIS.contains("arm64-v8a") -> "arm64"
                            Build.SUPPORTED_ABIS.contains("armeabi-v7a") -> "32bits"
                            else -> null
                        },
                    )
                    "canInstall" -> result.success(
                        Build.VERSION.SDK_INT < 26 || activity.packageManager.canRequestPackageInstalls(),
                    )
                    "openInstallSettings" -> {
                        val intent = if (Build.VERSION.SDK_INT >= 26) {
                            Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:${activity.packageName}"),
                            )
                        } else {
                            Intent(Settings.ACTION_SECURITY_SETTINGS)
                        }
                        activity.startActivity(intent)
                        result.success(null)
                    }
                    "install" -> {
                        UpdateDownloads.clearReadyNotification(activity)
                        val file = File(call.argument<String>("path")!!)
                        val uri = FileProvider.getUriForFile(
                            activity,
                            "${activity.packageName}.majprivio",
                            file,
                        )
                        val intent = Intent(Intent.ACTION_VIEW)
                            .setDataAndType(uri, "application/vnd.android.package-archive")
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        activity.startActivity(intent)
                        result.success(null)
                    }
                    // Lot 6.6 : téléchargement par le gestionnaire d'Android.
                    "enqueue" -> result.success(
                        UpdateDownloads.enqueue(
                            activity,
                            call.argument<String>("url")!!,
                            call.argument<String>("fileName")!!,
                        ),
                    )
                    "query" -> result.success(
                        UpdateDownloads.query(activity, call.argument<String>("fileName")!!),
                    )
                    "remove" -> {
                        UpdateDownloads.remove(activity)
                        result.success(null)
                    }
                    "stored" -> result.success(UpdateDownloads.stored(activity))
                    "takeReadyTap" -> {
                        val tapped = UpdateDownloads.readyTapped
                        UpdateDownloads.readyTapped = false
                        if (tapped) UpdateDownloads.clearReadyNotification(activity)
                        result.success(tapped)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("UPDATE_INSTALL_FAILED", e.javaClass.simpleName, null)
            }
        }
    }
}
