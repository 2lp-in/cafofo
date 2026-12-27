package `in`.twolp.cafofo

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.annotation.NonNull
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "in.twolp.cafofo/permissions"
    private val DOCUMENTS_CHANNEL = "in.twolp.cafofo/documents"
    private val MEDIASTORE_CHANNEL = "in.twolp.cafofo/mediastore"
    private val PERMISSIONS_REQUEST_CODE = 4242
    private var pendingResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "requestStoragePermissions" -> {
                    val permissions = getRequiredStoragePermissions()
                    val ungranted = permissions.filter {
                        ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
                    }

                    if (ungranted.isEmpty()) {
                        result.success(true)
                    } else {
                        pendingResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            ungranted.toTypedArray(),
                            PERMISSIONS_REQUEST_CODE
                        )
                    }
                }
                "hasStoragePermissions" -> {
                    val permissions = getRequiredStoragePermissions()
                    val allGranted = permissions.all {
                        ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED
                    }
                    result.success(allGranted)
                }
                else -> result.notImplemented()
            }
        }
        // MediaStore (#151): a mídia do aparelho é catalogada pelo
        // Android — o app consulta, não varre caminhos. A consulta
        // roda fora da thread principal e a resposta volta por ela.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MEDIASTORE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "queryMedia" -> {
                        Thread {
                            try {
                                val items = queryMediaStore()
                                runOnUiThread { result.success(items) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("ERR_SCAN_MEDIASTORE", e.message, null)
                                }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            }
        // DocumentsProvider (#62): o Flutter avisa que a configuração
        // mudou; quem lê os dados é o provedor, direto do config.json.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DOCUMENTS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "notifyChanged" -> {
                        contentResolver.notifyChange(
                            DocumentsContract.buildRootsUri(
                                CafofoDocumentsProvider.AUTHORITY
                            ),
                            null
                        )
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// Consulta o MediaStore (imagens + vídeos do armazenamento
    /// externo) e devolve os metadados de cada item. O caminho
    /// relativo (API 29+) é de onde o Dart tira a origem —
    /// Câmera, WhatsApp, Screenshots…; antes da 29, ele é
    /// derivado do caminho absoluto. DATE_MODIFIED vem em
    /// segundos no banco e sai em milissegundos daqui.
    private fun queryMediaStore(): List<Map<String, Any?>> {
        val collection = MediaStore.Files.getContentUri("external")
        val withRelativePath = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
        val projection = mutableListOf(
            MediaStore.Files.FileColumns.DATA,
            MediaStore.Files.FileColumns.DISPLAY_NAME,
            MediaStore.Files.FileColumns.SIZE,
            MediaStore.Files.FileColumns.DATE_MODIFIED,
            MediaStore.Files.FileColumns.MIME_TYPE
        )
        if (withRelativePath) {
            projection.add(MediaStore.Files.FileColumns.RELATIVE_PATH)
        }
        val selection = "${MediaStore.Files.FileColumns.MEDIA_TYPE} IN (?, ?)"
        val selectionArgs = arrayOf(
            MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE.toString(),
            MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO.toString()
        )
        val sortOrder = "${MediaStore.Files.FileColumns.DATE_MODIFIED} DESC"

        val items = mutableListOf<Map<String, Any?>>()
        contentResolver.query(
            collection, projection.toTypedArray(), selection, selectionArgs, sortOrder
        )?.use { cursor ->
            val dataIdx = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATA)
            val nameIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DISPLAY_NAME)
            val sizeIdx = cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.SIZE)
            val modifiedIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.DATE_MODIFIED)
            val mimeIdx =
                cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.MIME_TYPE)
            val relativeIdx = if (withRelativePath) {
                cursor.getColumnIndexOrThrow(MediaStore.Files.FileColumns.RELATIVE_PATH)
            } else {
                -1
            }
            while (cursor.moveToNext()) {
                val path = cursor.getString(dataIdx) ?: continue
                val relativePath = if (relativeIdx >= 0) {
                    cursor.getString(relativeIdx) ?: ""
                } else {
                    val parent = path.substringBeforeLast('/', "")
                    val storageRoot = "/storage/emulated/0/"
                    val rel = if (parent.startsWith(storageRoot)) {
                        parent.removePrefix(storageRoot)
                    } else {
                        parent
                    }
                    if (rel.isEmpty()) "" else "$rel/"
                }
                items.add(
                    mapOf(
                        "path" to path,
                        "name" to (cursor.getString(nameIdx) ?: ""),
                        "size" to cursor.getLong(sizeIdx),
                        "modified" to cursor.getLong(modifiedIdx) * 1000,
                        "mime" to (cursor.getString(mimeIdx) ?: ""),
                        "relativePath" to relativePath
                    )
                )
            }
        }
        return items
    }

    private fun getRequiredStoragePermissions(): Array<String> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            arrayOf(
                Manifest.permission.READ_MEDIA_IMAGES,
                Manifest.permission.READ_MEDIA_VIDEO
            )
        } else {
            arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSIONS_REQUEST_CODE) {
            val allGranted = grantResults.isNotEmpty() && grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingResult?.success(allGranted)
            pendingResult = null
        }
    }
}
