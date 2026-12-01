package com.privio.app

import android.app.DownloadManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import java.io.File

/**
 * Lot 6.6 (ADR-065) : mises à jour téléchargées par le gestionnaire de téléchargement
 * d'Android. Le téléchargement continue Privio fermé (avancement dans la notification du
 * système, reprise automatique après une coupure). Fichier dans le dossier privé externe
 * de Privio (aucune autorisation), vérifié par Privio (empreinte SHA-256) avant d'être
 * remis à l'installateur. Un seul téléchargement à la fois, retenu dans les préférences.
 */
object UpdateDownloads {
    const val ACTION_READY = "com.privio.app.UPDATE_READY"
    private const val PREFS = "privio_update"
    private const val CHANNEL = "privio_updates"
    private const val NOTIFICATION_ID = 6060

    /** Privio est-il au premier plan ? (pas de notification « prête » dans ce cas) */
    @Volatile var foreground = false

    /** Privio a été ouvert depuis la notification « prête » (lu une fois par Dart). */
    @Volatile var readyTapped = false

    private fun manager(c: Context) = c.getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
    private fun prefs(c: Context) = c.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun dir(c: Context): File = File(c.getExternalFilesDir(null), "privio_update").apply { mkdirs() }

    /** Lance (ou retrouve) le téléchargement de [fileName] ; renvoie son identifiant. */
    fun enqueue(c: Context, url: String, fileName: String): Long {
        val p = prefs(c)
        val known = p.getLong("id", -1)
        if (known >= 0 && p.getString("file", null) == fileName) {
            val s = query(c, fileName)
            if (s["status"] != "none" && s["status"] != "failed") return known
        }
        remove(c)
        val target = File(dir(c), fileName)
        if (target.exists()) target.delete()
        val request = DownloadManager.Request(Uri.parse(url))
            .setDestinationUri(Uri.fromFile(target))
            .setTitle("Mise à jour de Privio")
            .setDescription("Téléchargement en cours")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
            .setAllowedOverMetered(true)
            .setAllowedOverRoaming(false)
        val id = manager(c).enqueue(request)
        p.edit().putLong("id", id).putString("file", fileName).apply()
        return id
    }

    /** État du téléchargement de [fileName] : none, pending, running, paused, done, failed. */
    fun query(c: Context, fileName: String): Map<String, Any?> {
        val p = prefs(c)
        val id = p.getLong("id", -1)
        if (id < 0 || p.getString("file", null) != fileName) return mapOf("status" to "none")
        manager(c).query(DownloadManager.Query().setFilterById(id)).use { cur ->
            if (cur == null || !cur.moveToFirst()) return mapOf("status" to "none")
            val status = cur.getInt(cur.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
            val received = cur.getLong(cur.getColumnIndexOrThrow(DownloadManager.COLUMN_BYTES_DOWNLOADED_SO_FAR))
            val total = cur.getLong(cur.getColumnIndexOrThrow(DownloadManager.COLUMN_TOTAL_SIZE_BYTES))
            return mapOf(
                "status" to when (status) {
                    DownloadManager.STATUS_PENDING -> "pending"
                    DownloadManager.STATUS_RUNNING -> "running"
                    DownloadManager.STATUS_PAUSED -> "paused"
                    DownloadManager.STATUS_SUCCESSFUL -> "done"
                    else -> "failed"
                },
                "received" to received,
                "total" to total,
                "path" to File(dir(c), fileName).absolutePath,
            )
        }
    }

    /** Nom du fichier retenu, ou null. */
    fun stored(c: Context): String? = prefs(c).getString("file", null)

    /** Annule et efface le téléchargement retenu (et son fichier). */
    fun remove(c: Context) {
        val p = prefs(c)
        val id = p.getLong("id", -1)
        if (id >= 0) runCatching { manager(c).remove(id) }
        p.edit().clear().apply()
        NotificationManagerCompat.from(c).cancel(NOTIFICATION_ID)
    }

    /** Fin du téléchargement, Privio en arrière-plan ou fermé : notification « prête ». */
    fun onComplete(c: Context, id: Long) {
        val p = prefs(c)
        val file = p.getString("file", null) ?: return
        if (p.getLong("id", -1) != id || foreground) return
        if (query(c, file)["status"] != "done") return
        val nm = NotificationManagerCompat.from(c)
        if (!nm.areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            c.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Mises à jour", NotificationManager.IMPORTANCE_DEFAULT)
                    .apply { description = "Mise à jour de Privio prête à installer" },
            )
        }
        val open = Intent(c, MainActivity::class.java)
            .setAction(ACTION_READY)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val pending = PendingIntent.getActivity(
            c,
            NOTIFICATION_ID,
            open,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = NotificationCompat.Builder(c, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_privio)
            .setContentTitle("Mise à jour de Privio prête")
            .setContentText("Touchez pour l’installer.")
            .setContentIntent(pending)
            .setAutoCancel(true)
            .build()
        try {
            nm.notify(NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // Notifications refusées : l'installation sera proposée à l'ouverture de Privio.
        }
    }

    fun clearReadyNotification(c: Context) = NotificationManagerCompat.from(c).cancel(NOTIFICATION_ID)
}

/** Fin d'un téléchargement (envoyée par le gestionnaire de téléchargement d'Android). */
class UpdateDownloadReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != DownloadManager.ACTION_DOWNLOAD_COMPLETE) return
        val id = intent.getLongExtra(DownloadManager.EXTRA_DOWNLOAD_ID, -1)
        if (id >= 0) UpdateDownloads.onComplete(context, id)
    }
}
