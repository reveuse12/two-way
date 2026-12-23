package com.twoway.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts

class ScreenMirrorActivity : ComponentActivity() {
    private var maxWidth = 540
    private var fps = 15

    private val captureLauncher = registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { result ->
        val data = result.data
        if (result.resultCode == Activity.RESULT_OK && data != null) {
            val svc = Intent(this, ScreenMirrorService::class.java).apply {
                putExtra(ScreenMirrorService.EXTRA_RESULT_CODE, result.resultCode)
                putExtra(ScreenMirrorService.EXTRA_RESULT_DATA, data)
                putExtra(ScreenMirrorService.EXTRA_MAX_WIDTH, maxWidth)
                putExtra(ScreenMirrorService.EXTRA_FPS, fps)
            }
            startForegroundService(svc)
        } else {
            ConnectionHub.activeClient?.sendScreenMirrorState(false, message = "Cancelled on phone")
        }
        finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        maxWidth = intent.getIntExtra(ScreenMirrorService.EXTRA_MAX_WIDTH, 540)
        fps = intent.getIntExtra(ScreenMirrorService.EXTRA_FPS, 15)
        val mgr = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as? MediaProjectionManager
        if (mgr == null) {
            ConnectionHub.activeClient?.sendScreenMirrorState(false, message = "MediaProjection unavailable")
            finish()
            return
        }
        captureLauncher.launch(mgr.createScreenCaptureIntent())
    }
}
