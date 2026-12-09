package __PACKAGE__

import android.app.Activity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import net.sf.sevenzipjbinding.ExtractOperationResult
import net.sf.sevenzipjbinding.IInArchive
import net.sf.sevenzipjbinding.ISequentialOutStream
import net.sf.sevenzipjbinding.SevenZip
import net.sf.sevenzipjbinding.SevenZipException
import net.sf.sevenzipjbinding.impl.RandomAccessFileInStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.util.concurrent.Executors

/**
 * Unpacks zip, rar (old and new), 7z, tar, gz, bz2, xz, iso and cab files for
 * the file browser, using 7-Zip (7-Zip-JBinding).
 */
object DeskArchive {
    private val worker = Executors.newSingleThreadExecutor()
    @Volatile private var cancel = false

    private class Cancelled : Exception()

    fun register(activity: Activity, engine: FlutterEngine) {
        val ch = MethodChannel(engine.dartExecutor.binaryMessenger, "desk/archive")
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "extract" -> {
                    val path = call.argument<String>("path") ?: ""
                    val dest = call.argument<String>("dest") ?: ""
                    val password = call.argument<String>("password")
                    cancel = false
                    worker.execute {
                        val out = try {
                            extract(path, dest, password) { done, total, name ->
                                activity.runOnUiThread {
                                    ch.invokeMethod("progress", mapOf("done" to done, "total" to total, "name" to name))
                                }
                            }
                        } catch (e: Cancelled) {
                            mapOf("error" to "cancelled")
                        } catch (e: Throwable) {
                            mapOf("error" to "failed", "message" to (e.message ?: e.javaClass.simpleName))
                        }
                        activity.runOnUiThread { result.success(out) }
                    }
                }
                "cancel" -> {
                    cancel = true
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun extract(
        path: String,
        dest: String,
        password: String?,
        progress: (Long, Long, String) -> Unit,
    ): Map<String, Any> {
        val root = File(dest).canonicalFile
        root.mkdirs()
        RandomAccessFile(path, "r").use { raf ->
            val archive: IInArchive = try {
                if (password.isNullOrEmpty()) SevenZip.openInArchive(null, RandomAccessFileInStream(raf))
                else SevenZip.openInArchive(null, RandomAccessFileInStream(raf), password)
            } catch (e: SevenZipException) {
                // Archives with hidden file names can't even be opened without the password.
                val msg = e.message ?: ""
                if (password.isNullOrEmpty() && (msg.contains("password", true) || msg.contains("encrypt", true))) {
                    return mapOf("error" to "password")
                }
                return mapOf("error" to "failed", "message" to "This isn't an archive ClassicDesk can open.")
            }
            try {
                val items = archive.simpleInterface.archiveItems
                val total = items.sumOf { maxOf(it.size ?: 0L, 0L) }
                var done = 0L
                var files = 0
                for (item in items) {
                    if (cancel) throw Cancelled()
                    val rel = (item.path ?: "").replace('\\', '/').trimStart('/')
                    if (rel.isEmpty()) continue
                    val target = File(root, rel).canonicalFile
                    // Never write outside the chosen folder ("../" tricks).
                    if (!target.path.startsWith(root.path + File.separator) && target != root) continue
                    if (item.isFolder) {
                        target.mkdirs()
                        continue
                    }
                    target.parentFile?.mkdirs()
                    progress(done, total, rel)
                    val fos = FileOutputStream(target)
                    val res = try {
                        item.extractSlow(ISequentialOutStream { data ->
                            if (cancel) throw SevenZipException("cancelled")
                            fos.write(data)
                            done += data.size
                            data.size
                        }, password ?: "")
                    } catch (e: SevenZipException) {
                        fos.close()
                        target.delete()
                        if (cancel) throw Cancelled()
                        throw e
                    }
                    fos.close()
                    if (res != ExtractOperationResult.OK) {
                        target.delete()
                        if (item.isEncrypted &&
                            res.name in setOf("WRONG_PASSWORD", "DATAERROR", "CRCERROR", "UNSUPPORTEDMETHOD")
                        ) {
                            return mapOf("error" to if (password.isNullOrEmpty()) "password" else "wrongPassword")
                        }
                        return mapOf("error" to "failed", "message" to "'$rel' is damaged ($res).")
                    }
                    item.lastWriteTime?.let { target.setLastModified(it.time) }
                    files++
                }
                progress(total, total, "")
                return mapOf("ok" to true, "files" to files)
            } finally {
                archive.close()
            }
        }
    }
}
