package com.privio.app

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Lot 7.5 : canal « privio/video » — préparation d'une vidéo sur le téléphone, avant envoi.
 *
 * - « probe » : durée, dimensions d'affichage (rotation appliquée), présence d'une image ;
 * - « transcode » : recompression par Media3 Transformer (bibliothèque de Google) en H.264 +
 *   AAC, petit côté ramené à 480 px au plus (jamais agrandi), débit fixé, coupée à la durée
 *   maximale ; HDR ramené en SDR (Android 10 et plus) ;
 * - « progress » / « cancel » : avancement (0 à 100) et abandon ;
 * - « thumbnail » : première image en JPEG (480 px au plus), pour l'aperçu.
 *
 * Les fichiers restent dans le dossier privé de l'application ; Dart les lit puis les efface.
 * Le serveur revérifie la vidéo et en retire lui-même toutes les métadonnées.
 *
 * Transformer est marqué « instable » par Google (API susceptible d'évoluer) : version figée
 * (1.9.2, celle du lecteur vidéo) et usage accepté explicitement.
 */
@androidx.annotation.OptIn(markerClass = [UnstableApi::class])
class VideoChannel(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var transformer: Transformer? = null
    private val progress = ProgressHolder()

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "privio/video").setMethodCallHandler { call, result ->
            when (call.method) {
                "probe" -> background(result) { probe(call.argument<String>("path")!!) }
                "thumbnail" -> background(result) {
                    thumbnail(
                        call.argument<String>("path")!!,
                        call.argument<String>("output")!!,
                        call.argument<Int>("maxSide") ?: 480,
                    )
                }
                "transcode" -> transcode(
                    call.argument<String>("path")!!,
                    call.argument<String>("output")!!,
                    (call.argument<Number>("maxMs") ?: 60000).toLong(),
                    (call.argument<Number>("startMs") ?: 0).toLong(),
                    call.argument<Int>("shortSide") ?: 480,
                    call.argument<Int>("videoBitrate") ?: 1_000_000,
                    result,
                )
                "progress" -> {
                    val t = transformer
                    result.success(
                        if (t != null && t.getProgress(progress) == Transformer.PROGRESS_STATE_AVAILABLE) {
                            progress.progress
                        } else {
                            null
                        },
                    )
                }
                "cancel" -> {
                    transformer?.cancel()
                    transformer = null
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Travail long hors du fil principal ; réponse sur le fil principal. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("VIDEO_UNREADABLE", e.javaClass.simpleName, null) }
            }
        }
    }

    private class Info(
        val durationMs: Long,
        val width: Int,
        val height: Int,
        val hasVideo: Boolean,
        val hasAudio: Boolean,
    )

    private fun info(path: String): Info {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            fun num(key: Int) = r.extractMetadata(key)?.toLongOrNull() ?: 0L
            val w = num(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH).toInt()
            val h = num(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT).toInt()
            val rotation = num(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION).toInt()
            val turned = rotation == 90 || rotation == 270
            return Info(
                durationMs = num(MediaMetadataRetriever.METADATA_KEY_DURATION),
                width = if (turned) h else w,
                height = if (turned) w else h,
                hasVideo = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) == "yes",
                hasAudio = r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes",
            )
        } finally {
            r.release()
        }
    }

    private fun probe(path: String): Map<String, Any> {
        val i = info(path)
        return mapOf(
            "durationMs" to i.durationMs,
            "width" to i.width,
            "height" to i.height,
            "hasVideo" to i.hasVideo,
        )
    }

    private fun thumbnail(path: String, output: String, maxSide: Int): Map<String, Any> {
        val r = MediaMetadataRetriever()
        try {
            r.setDataSource(path)
            // L'image rendue tient déjà compte de la rotation de la vidéo.
            val frame = r.getFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                ?: throw IllegalStateException("NO_FRAME")
            val scale = min(1.0, maxSide.toDouble() / max(frame.width, frame.height))
            val w = max(1, (frame.width * scale).roundToInt())
            val h = max(1, (frame.height * scale).roundToInt())
            val small = if (scale < 1.0) Bitmap.createScaledBitmap(frame, w, h, true) else frame
            FileOutputStream(File(output)).use { small.compress(Bitmap.CompressFormat.JPEG, 70, it) }
            if (small !== frame) small.recycle()
            frame.recycle()
            return mapOf("width" to w, "height" to h)
        } finally {
            r.release()
        }
    }

    private fun transcode(
        path: String,
        output: String,
        maxMs: Long,
        startMs: Long,
        shortSide: Int,
        videoBitrate: Int,
        result: MethodChannel.Result,
    ) {
        if (transformer != null) {
            result.error("VIDEO_BUSY", null, null)
            return
        }
        worker.execute {
            val source = try {
                info(path)
            } catch (e: Exception) {
                main.post { result.error("VIDEO_UNREADABLE", e.javaClass.simpleName, null) }
                return@execute
            }
            main.post { start(path, output, maxMs, startMs, shortSide, videoBitrate, source, result) }
        }
    }

    private fun start(
        path: String,
        output: String,
        maxMs: Long,
        startMs: Long,
        shortSide: Int,
        videoBitrate: Int,
        source: Info,
        result: MethodChannel.Result,
    ) {
        if (!source.hasVideo || source.width < 1 || source.height < 1) {
            result.error("VIDEO_UNREADABLE", "NO_VIDEO", null)
            return
        }
        // Petit côté ramené à [shortSide] au plus (jamais agrandi), pair pour l'encodeur.
        val target = min(shortSide, min(source.width, source.height)).let { it - it % 2 }
        val item = MediaItem.Builder()
            .setUri(Uri.fromFile(File(path)))
            .setClippingConfiguration(
                // Lot 7.9 : passage choisi par la personne (début), durée maximale ensuite.
                MediaItem.ClippingConfiguration.Builder()
                    .setStartPositionMs(startMs.coerceAtLeast(0))
                    .setEndPositionMs(startMs.coerceAtLeast(0) + maxMs)
                    .build(),
            )
            .build()
        val edited = EditedMediaItem.Builder(item)
            .setEffects(Effects(listOf(), listOf(Presentation.createForShortSide(target))))
            .build()
        // Vidéo sans son : séquence image seule (sinon Transformer attendrait une piste son).
        val sequence = if (source.hasAudio) {
            EditedMediaItemSequence.withAudioAndVideoFrom(listOf(edited))
        } else {
            EditedMediaItemSequence.withVideoFrom(listOf(edited))
        }
        val composition = Composition.Builder(sequence)
            .apply {
                if (Build.VERSION.SDK_INT >= 29) {
                    setHdrMode(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL)
                }
            }
            .build()
        val encoders = DefaultEncoderFactory.Builder(context)
            .setRequestedVideoEncoderSettings(
                VideoEncoderSettings.Builder().setBitrate(videoBitrate).build(),
            )
            .setRequestedAudioEncoderSettings(AudioEncoderSettings.Builder().setBitrate(64_000).build())
            .build()
        val t = Transformer.Builder(context)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(encoders)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    transformer = null
                    result.success(mapOf("bytes" to exportResult.fileSizeBytes))
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException,
                ) {
                    transformer = null
                    result.error("VIDEO_TRANSCODE_FAILED", exportException.errorCodeName, null)
                }
            })
            .build()
        transformer = t
        try {
            t.start(composition, output)
        } catch (e: Exception) {
            transformer = null
            result.error("VIDEO_TRANSCODE_FAILED", e.javaClass.simpleName, null)
        }
    }
}
