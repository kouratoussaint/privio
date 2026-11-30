package com.privio.app

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Lot 7.6 : canal « privio/document » — documents PDF.
 *
 * - « pick » : sélecteur de documents du système (PDF seulement, AUCUNE autorisation de lire
 *   les fichiers du téléphone) ; le document choisi est copié dans le dossier privé de
 *   Privio (au plus maxBytes + 1 octet : au-delà, « trop lourd » sans tout copier) ;
 * - « pages » : nombre de pages (lecteur PDF intégré à Android) ; un document protégé par
 *   mot de passe est signalé (DOCUMENT_PROTECTED) ;
 * - « render » : une page en image JPEG à la largeur demandée (le document n'est jamais
 *   ouvert par une autre application : ni script, ni lien, ni formulaire exécuté) ;
 * - « close » : libère le lecteur d'un document.
 *
 * Le lanceur du sélecteur est créé avec l'activité (exigence d'Android) ; Dart lit puis
 * efface les fichiers de travail.
 */
class DocumentChannel(private val activity: FragmentActivity) {
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var pendingMax: Long = 0
    private val open = mutableMapOf<String, Pair<ParcelFileDescriptor, PdfRenderer>>()

    private val launcher: ActivityResultLauncher<Array<String>> =
        activity.registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            val result = pending ?: return@registerForActivityResult
            pending = null
            if (uri == null) {
                result.success(null)
            } else {
                worker.execute { copy(uri, pendingMax, result) }
            }
        }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "privio/document").setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> {
                    if (pending != null) {
                        result.error("DOCUMENT_BUSY", null, null)
                    } else {
                        pending = result
                        pendingMax = (call.argument<Number>("maxBytes") ?: 10_485_760).toLong()
                        try {
                            launcher.launch(arrayOf("application/pdf"))
                        } catch (e: Exception) {
                            pending = null
                            result.error("DOCUMENT_PICKER_UNAVAILABLE", e.javaClass.simpleName, null)
                        }
                    }
                }
                "pages" -> background(result) { renderer(call.argument<String>("path")!!).pageCount }
                "render" -> background(result) {
                    render(
                        call.argument<String>("path")!!,
                        call.argument<Int>("page") ?: 0,
                        call.argument<Int>("width") ?: 1080,
                    )
                }
                "close" -> background(result) {
                    close(call.argument<String>("path")!!)
                    null
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: SecurityException) {
                main.post { result.error("DOCUMENT_PROTECTED", null, null) }
            } catch (e: Exception) {
                main.post { result.error("DOCUMENT_UNREADABLE", e.javaClass.simpleName, null) }
            }
        }
    }

    /** Copie le document choisi dans le dossier privé (jamais plus de max + 1 octet). */
    private fun copy(uri: Uri, max: Long, result: MethodChannel.Result) {
        try {
            val resolver = activity.contentResolver
            var name = "Document.pdf"
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst()) c.getString(0)?.let { if (it.isNotBlank()) name = it }
            }
            val dir = File(activity.cacheDir, "privio_docs").apply { mkdirs() }
            val out = File(dir, "${System.nanoTime()}.pdf")
            var total = 0L
            var tooLarge = false
            resolver.openInputStream(uri)?.use { input ->
                FileOutputStream(out).use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        total += n
                        if (total > max) {
                            tooLarge = true
                            break
                        }
                        output.write(buffer, 0, n)
                    }
                }
            } ?: throw IllegalStateException("NO_STREAM")
            if (tooLarge) out.delete()
            main.post {
                result.success(
                    mapOf(
                        "path" to if (tooLarge) null else out.absolutePath,
                        "name" to name,
                        "bytes" to total,
                        "tooLarge" to tooLarge,
                    ),
                )
            }
        } catch (e: Exception) {
            main.post { result.error("DOCUMENT_UNREADABLE", e.javaClass.simpleName, null) }
        }
    }

    private fun renderer(path: String): PdfRenderer {
        open[path]?.let { return it.second }
        val fd = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = try {
            PdfRenderer(fd)
        } catch (e: Exception) {
            fd.close()
            throw e
        }
        open[path] = fd to renderer
        return renderer
    }

    private fun render(path: String, index: Int, width: Int): ByteArray {
        val renderer = renderer(path)
        val page = renderer.openPage(index.coerceIn(0, renderer.pageCount - 1))
        try {
            val w = min(max(width, 200), 2000)
            val h = max(1, (w.toDouble() * page.height / max(1, page.width)).roundToInt())
            val bitmap = Bitmap.createBitmap(w, min(h, 4000), Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            val bytes = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, 88, bytes)
            bitmap.recycle()
            return bytes.toByteArray()
        } finally {
            page.close()
        }
    }

    private fun close(path: String) {
        open.remove(path)?.let { (fd, renderer) ->
            renderer.close()
            fd.close()
        }
    }
}
