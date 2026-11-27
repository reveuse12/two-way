package com.twoway.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat

private val TwoWayMonochromeColors = lightColorScheme(
    primary = Color(0xFF000000),
    onPrimary = Color(0xFFFFFFFF),
    secondary = Color(0xFF18181B),
    onSecondary = Color(0xFFFFFFFF),
    background = Color(0xFFFFFFFF),
    onBackground = Color(0xFF000000),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF000000),
    surfaceVariant = Color(0xFFF4F4F5),
    onSurfaceVariant = Color(0xFF18181B),
    outline = Color(0xFFD4D4D8)
)

class MainActivity : ComponentActivity() {
    private val logsState = mutableStateListOf<String>()
    private var mediaAndBatteryObserver: MediaAndBatteryObserver? = null
    private var hasNotifAccessState by mutableStateOf(false)
    private var hasPostNotifState by mutableStateOf(false)

    private val notifPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        refreshPermissionStates()
        addLog("POST_NOTIFICATIONS granted=$granted")
    }

    private val filePickerLauncher = registerForActivityResult(
        ActivityResultContracts.OpenDocument()
    ) { uri: Uri? ->
        if (uri != null) {
            sendPickedFile(uri)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val observer = MediaAndBatteryObserver(applicationContext)
        mediaAndBatteryObserver = observer

        SpikeState.onClipboardCaptured = { text, latency ->
            addLog("Trampoline read (${latency}ms): \"$text\"")
        }
        SpikeState.onServiceStatus = { status ->
            if (status == "PAIRED") {
                observer.start()
            } else {
                addLog(status)
            }
        }
        SpikeState.onMediaCommand = { cmd ->
            observer.executeCommand(cmd)
        }

        refreshPermissionStates()

        setContent {
            MaterialTheme(colorScheme = TwoWayMonochromeColors) {
                TwoWayLandingPage(
                    logs = logsState,
                    hasNotificationAccess = hasNotifAccessState,
                    hasPostNotifications = hasPostNotifState,
                    onRequestPostNotifications = {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            notifPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                        }
                    },
                    onOpenNotificationAccess = {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    },
                    onOpenBatterySettings = {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    },
                    onTestTrampoline = {
                        startActivity(Intent(this, ClipboardTrampolineActivity::class.java))
                    },
                    onStartService = {
                        startForegroundService(Intent(this, SyncForegroundService::class.java))
                    },
                    onPickAndSendFile = {
                        filePickerLauncher.launch(arrayOf("*/*"))
                    },
                    onConnectMac = { rawUri ->
                        val parsed = PairingParser.parse(rawUri)
                        if (parsed == null) {
                            addLog("Invalid pairing URI")
                        } else {
                            addLog("Connecting to ${parsed.ip}:${parsed.port}...")
                            ConnectionHub.activeClient?.close()
                            val client = DualLaneClient(applicationContext, parsed) { msg ->
                                runOnUiThread { addLog(msg) }
                            }
                            ConnectionHub.activeClient = client
                            client.connect()
                        }
                    }
                )
            }
        }
    }

    private fun sendPickedFile(uri: Uri) {
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: return
        var name = "file"
        contentResolver.query(uri, null, null, null, null)?.use { cursor ->
            val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0 && cursor.moveToFirst()) {
                name = cursor.getString(idx) ?: "file"
            }
        }
        val mime = contentResolver.getType(uri) ?: "application/octet-stream"
        ConnectionHub.activeClient?.sendFile(name, mime, bytes)
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionStates()
    }

    private fun refreshPermissionStates() {
        hasNotifAccessState = NotificationManagerCompat
            .getEnabledListenerPackages(this)
            .contains(packageName)
        hasPostNotifState = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    private fun addLog(line: String) {
        logsState.add(line)
    }

    override fun onDestroy() {
        mediaAndBatteryObserver?.stop()
        ConnectionHub.activeClient?.close()
        super.onDestroy()
    }
}

@Composable
fun TwoWayLandingPage(
    logs: List<String>,
    hasNotificationAccess: Boolean,
    hasPostNotifications: Boolean,
    onRequestPostNotifications: () -> Unit,
    onOpenNotificationAccess: () -> Unit,
    onOpenBatterySettings: () -> Unit,
    onTestTrampoline: () -> Unit,
    onStartService: () -> Unit,
    onPickAndSendFile: () -> Unit,
    onConnectMac: (String) -> Unit
) {
    var pairUri by remember { mutableStateOf("") }

    Surface(modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Text("TwoWay", style = MaterialTheme.typography.headlineLarge)
            Text(
                "Phase 2 — Clipboard, Media Controls, Battery & Guided Setup",
                style = MaterialTheme.typography.bodyMedium
            )

            // 4-Step Progressive Permission Checklist
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text("Setup Checklist", style = MaterialTheme.typography.titleSmall)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = onOpenNotificationAccess) {
                            Text(if (hasNotificationAccess) "✓ Notification Access" else "1. Notification Access")
                        }
                        OutlinedButton(onClick = onRequestPostNotifications) {
                            Text(if (hasPostNotifications) "✓ Alerts" else "2. Alerts")
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = onOpenBatterySettings) {
                            Text("3. Battery Unrestricted")
                        }
                        OutlinedButton(onClick = onStartService) {
                            Text("4. Start Sync Service")
                        }
                    }
                }
            }

            OutlinedTextField(
                value = pairUri,
                onValueChange = { pairUri = it },
                label = { Text("Paste twoway://pair?... URI from Mac") },
                singleLine = true,
                modifier = Modifier.fillMaxWidth()
            )

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { onConnectMac(pairUri) }) {
                    Text("Pair & Connect")
                }
                OutlinedButton(onClick = onPickAndSendFile) {
                    Text("Send File")
                }
                OutlinedButton(onClick = onTestTrampoline) {
                    Text("Copy to Mac")
                }
            }

            HorizontalDivider()
            Text("Logs", style = MaterialTheme.typography.titleMedium)

            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                items(logs) { line ->
                    Text(line, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }
}
