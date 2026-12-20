package com.twoway.app

import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import java.io.File

class QuickCameraActivity : ComponentActivity() {
    private var outputUri: Uri? = null

    private val takePictureLauncher = registerForActivityResult(
        ActivityResultContracts.TakePicture()
    ) { saved ->
        val uri = outputUri
        if (saved && uri != null) {
            ConnectionHub.activeClient?.sendFileUri(uri, fileName = "CameraSnap_${System.currentTimeMillis()}.jpg", mimeType = "image/jpeg")
        }
        finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val file = File(cacheDir, "snap_${System.currentTimeMillis()}.jpg")
        val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)
        outputUri = uri
        takePictureLauncher.launch(uri)
    }
}
