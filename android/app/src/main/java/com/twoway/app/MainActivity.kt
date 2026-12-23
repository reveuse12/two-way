package com.twoway.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.format.Formatter
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.shrinkVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import com.google.mlkit.vision.barcode.common.Barcode

private val TwoWayLightColors = lightColorScheme(
    primary = Color(0xFF0F172A),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFF0F172A),
    onPrimaryContainer = Color(0xFFFFFFFF),
    secondary = Color(0xFF334155),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFF1F5F9),
    onSecondaryContainer = Color(0xFF0F172A),
    background = Color(0xFFFFFFFF),
    onBackground = Color(0xFF0F172A),
    surface = Color(0xFFFFFFFF),
    onSurface = Color(0xFF0F172A),
    surfaceVariant = Color(0xFFF8FAFC),
    onSurfaceVariant = Color(0xFF475569),
    surfaceContainerLowest = Color(0xFFFFFFFF),
    surfaceContainerLow = Color(0xFFF8FAFC),
    surfaceContainer = Color(0xFFF1F5F9),
    surfaceContainerHigh = Color(0xFFE2E8F0),
    surfaceContainerHighest = Color(0xFFCBD5E1),
    outline = Color(0xFFE2E8F0),
    outlineVariant = Color(0xFFF1F5F9)
)

private val TwoWayDarkColors = darkColorScheme(
    primary = Color(0xFF34D399),
    onPrimary = Color(0xFF062E22),
    primaryContainer = Color(0xFF064E3B),
    onPrimaryContainer = Color(0xFFD1FAE5),
    secondary = Color(0xFF94A3B8),
    onSecondary = Color(0xFF0F172A),
    secondaryContainer = Color(0xFF1E293B),
    onSecondaryContainer = Color(0xFFF8FAFC),
    background = Color(0xFF0B1120),
    onBackground = Color(0xFFF8FAFC),
    surface = Color(0xFF0F172A),
    onSurface = Color(0xFFF8FAFC),
    surfaceVariant = Color(0xFF1E293B),
    onSurfaceVariant = Color(0xFF94A3B8),
    surfaceContainerLowest = Color(0xFF0B1120),
    surfaceContainerLow = Color(0xFF111827),
    surfaceContainer = Color(0xFF1E293B),
    surfaceContainerHigh = Color(0xFF334155),
    surfaceContainerHighest = Color(0xFF475569),
    outline = Color(0xFF334155),
    outlineVariant = Color(0xFF1E293B)
)

class MainActivity : ComponentActivity() {
    private val logsState = mutableStateListOf<String>()
    private val recentClipsState = mutableStateListOf<String>()
    private val transfersState = mutableStateListOf<FileTransferStatus>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var mediaAndBatteryObserver: MediaAndBatteryObserver? = null
    private var hasNotifAccessState by mutableStateOf(false)
    private var hasPostNotifState by mutableStateOf(false)
    private var hasBatteryUnrestrictedState by mutableStateOf(false)
    private var hasSmsPermissionState by mutableStateOf(false)
    private var hasDndPolicyState by mutableStateOf(false)
    private var hasRemoteTouchState by mutableStateOf(false)
    private var isPairedState by mutableStateOf(false)
    private var isAuthExpiredState by mutableStateOf(false)
    private var pairedHostState by mutableStateOf("")
    private var pairedMacNameState by mutableStateOf("")
    private var nearbyMacState by mutableStateOf<NearbyMac?>(null)
    private var pendingPinCodeState by mutableStateOf("")
    private var pendingPinHostState by mutableStateOf("")
    private var photoPermissionRequiredState by mutableStateOf(false)
    private var isCellularOnlyState by mutableStateOf(false)
    private var availableUpdateState by mutableStateOf<AppUpdateInfo?>(null)
    private var updateCheckStatusState by mutableStateOf("")

    private val photoPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            photoPermissionRequiredState = false
            ConnectionHub.activeClient?.sendRecentPhotos(12)
            addLog("Photo access granted — synced recent photos to Mac")
        } else {
            addLog("Photo access denied")
        }
    }

    private val smsPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        refreshPermissionStates()
        addLog("Direct SMS permission: ${if (granted) "granted" else "denied"}")
    }

    private val notifPermLauncher = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        refreshPermissionStates()
        addLog("Alerts permission: ${if (granted) "granted" else "denied"}")
    }

    private val filePickerLauncher = registerForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris: List<Uri> ->
        if (uris.isNotEmpty()) sendPickedFiles(uris)
    }

    private val mediaPickerLauncher = registerForActivityResult(
        ActivityResultContracts.PickMultipleVisualMedia()
    ) { uris: List<Uri> ->
        if (uris.isNotEmpty()) sendPickedFiles(uris)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val observer = MediaAndBatteryObserver(applicationContext)
        mediaAndBatteryObserver = observer

        SpikeState.onClipboardCaptured = { text, _ ->
            addLog("Clipboard sent to Mac (${text.length} chars)")
        }
        SpikeState.onServiceStatus = { status ->
            runOnUiThread {
                when {
                    status == "PAIRED" -> {
                        isPairedState = true
                        isAuthExpiredState = false
                        pendingPinCodeState = ""
                        pendingPinHostState = ""
                        observer.start()
                    }
                    status == "DISCONNECTED" -> {
                        isPairedState = false
                        pendingPinCodeState = ""
                    }
                    status == "AUTH_EXPIRED" -> {
                        isPairedState = false
                        isAuthExpiredState = true
                        pendingPinCodeState = ""
                    }
                    status.startsWith("PAIRED_HOST:") -> {
                        pairedMacNameState = status.removePrefix("PAIRED_HOST:")
                    }
                    status.startsWith("ENDPOINT:") -> {
                        pairedHostState = status.removePrefix("ENDPOINT:")
                    }
                    status == "NotificationListener connected" -> {}
                    else -> addLog(status)
                }
            }
        }
        SpikeState.onMediaCommand = { cmd -> observer.executeCommand(cmd) }
        SpikeState.onPinPrompt = { pin, host ->
            runOnUiThread {
                pendingPinCodeState = pin
                pendingPinHostState = host
            }
        }
        SpikeState.onPhotoPermissionRequired = { required ->
            runOnUiThread {
                photoPermissionRequiredState = required
            }
        }
        SpikeState.onClipRecorded = { rawText ->
            val trimmed = rawText.trim()
            if (trimmed.isNotEmpty() && trimmed.length <= 2000) {
                runOnUiThread {
                    recentClipsState.remove(trimmed)
                    recentClipsState.add(0, trimmed)
                    if (recentClipsState.size > 10) {
                        recentClipsState.removeAt(recentClipsState.lastIndex)
                    }
                }
            }
        }
        SpikeState.onTransferProgress = { status ->
            runOnUiThread {
                val idx = transfersState.indexOfFirst { it.transferId == status.transferId }
                if (idx >= 0) {
                    transfersState[idx] = status
                } else {
                    transfersState.add(0, status)
                }
                if (status.isDone) {
                    mainHandler.postDelayed({
                        transfersState.removeAll { it.transferId == status.transferId && it.isDone }
                    }, 3000L)
                }
            }
        }

        refreshPermissionStates()
        PairedMacStore.loadRecord(this)?.let { rec ->
            pairedHostState = "${rec.ip}:${rec.port}"
            pairedMacNameState = rec.macName
        }
        handleDeepLink(intent)

        // Auto-reconnect if already paired earlier and no deep link provided
        if (ConnectionHub.activeClient == null) {
            PairedMacStore.load(this)?.let { saved ->
                connectWithParams(saved, saveOnConnect = false)
            }
        }

        AppUpdateChecker.checkLatest(this) { info ->
            runOnUiThread {
                if (info != null && !AppUpdateChecker.isDismissed(this, info)) {
                    availableUpdateState = info
                }
            }
        }

        setContent {
            val colors = if (isSystemInDarkTheme()) TwoWayDarkColors else TwoWayLightColors
            MaterialTheme(colorScheme = colors) {
                TwoWayLandingPage(
                    logs = logsState,
                    recentClips = recentClipsState,
                    transfers = transfersState,
                    isPaired = isPairedState,
                    isAuthExpired = isAuthExpiredState,
                    pairedHost = pairedHostState,
                    pairedMacName = pairedMacNameState,
                    hasNotificationAccess = hasNotifAccessState,
                    hasPostNotifications = hasPostNotifState,
                    hasBatteryUnrestricted = hasBatteryUnrestrictedState,
                    hasSmsPermission = hasSmsPermissionState,
                    hasDndPolicy = hasDndPolicyState,
                    hasRemoteTouch = hasRemoteTouchState,
                    onOpenAccessibilitySettings = {
                        startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                    },
                    nearbyMac = nearbyMacState,
                    pendingPinCode = pendingPinCodeState,
                    pendingPinHost = pendingPinHostState,
                    photoPermissionRequired = photoPermissionRequiredState,
                    isCellularOnly = isCellularOnlyState,
                    availableUpdate = availableUpdateState,
                    updateCheckStatus = updateCheckStatusState,
                    onCheckForUpdate = {
                        updateCheckStatusState = "Checking..."
                        AppUpdateChecker.checkLatest(this) { info ->
                            runOnUiThread {
                                if (info != null) {
                                    availableUpdateState = info
                                    updateCheckStatusState = "Update available: ${info.versionTag}"
                                } else {
                                    updateCheckStatusState = "You're up to date"
                                }
                            }
                        }
                    },
                    onInstallUpdate = { info ->
                        runCatching {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(info.downloadUrl)))
                        }
                    },
                    onDismissUpdate = { info ->
                        AppUpdateChecker.dismiss(this, info)
                        availableUpdateState = null
                    },
                    onScanQr = { startQrScanner() },
                    onReconnect = {
                        MacDiscoveryHub.restart()
                        ensureDiscovery()
                        PairedMacStore.load(this)?.let { saved ->
                            connectWithParams(saved, saveOnConnect = false)
                        } ?: addLog("No previously paired Mac found — scan QR code first")
                    },
                    onRequestPostNotifications = {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            notifPermLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
                        }
                    },
                    onRequestSmsPermission = {
                        smsPermLauncher.launch(Manifest.permission.SEND_SMS)
                    },
                    onOpenDndSettings = {
                        runCatching { startActivity(Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)) }
                    },
                    onToggleMirror = {
                        if (ScreenMirrorService.isRunning) {
                            startService(Intent(this, ScreenMirrorService::class.java).apply { action = ScreenMirrorService.ACTION_STOP })
                        } else {
                            startActivity(Intent(this, ScreenMirrorActivity::class.java))
                        }
                    },
                    onOpenNotificationAccess = {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    },
                    onOpenBatterySettings = {
                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                    },
                    onStartService = {
                        startForegroundService(Intent(this, SyncForegroundService::class.java))
                    },
                    onTestTrampoline = {
                        startActivity(Intent(this, ClipboardTrampolineActivity::class.java))
                    },
                    onPickAndSendPhotos = {
                        mediaPickerLauncher.launch(
                            PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)
                        )
                    },
                    onPickAndSendFile = {
                        filePickerLauncher.launch(arrayOf("*/*"))
                    },
                    onConnectMac = { rawUri ->
                        val parsed = PairingParser.parse(rawUri)
                        if (parsed != null) {
                            connectWithParams(parsed, saveOnConnect = true)
                        } else {
                            val trimmed = rawUri.trim()
                            val saved = PairedMacStore.load(this)
                            if (saved != null && trimmed.isNotEmpty() && !trimmed.contains("://")) {
                                val parts = trimmed.split(":")
                                val host = parts[0].trim()
                                val port = parts.getOrNull(1)?.toIntOrNull() ?: saved.port
                                val direct = saved.copy(ip = host, port = port, nonce = "")
                                connectWithParams(direct, saveOnConnect = true)
                                addLog("Connecting directly to $host:$port")
                            } else {
                                addLog("Enter a twoway://pair link or <IP/Tailscale host> (after initial pair)")
                            }
                        }
                    },
                    onPairNearbyMac = { mac ->
                        if (mac.fingerprint.isBlank()) {
                            addLog("Nearby Mac fingerprint not ready yet — try QR or wait 2s")
                        } else {
                            val pinParams = PairingParams(
                                ip = mac.ip,
                                port = mac.port,
                                certSha256 = mac.fingerprint,
                                nonce = "NEARBY_PIN"
                            )
                            connectWithParams(pinParams, saveOnConnect = false)
                            addLog("Requesting 6-digit PIN pairing with ${mac.name}...")
                        }
                    },
                    onRequestPhotoPermission = {
                        val perm = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            Manifest.permission.READ_MEDIA_IMAGES
                        } else {
                            Manifest.permission.READ_EXTERNAL_STORAGE
                        }
                        photoPermLauncher.launch(perm)
                    },
                    onOpenHotspotSettings = {
                        runCatching {
                            startActivity(Intent(Settings.ACTION_WIRELESS_SETTINGS))
                        }
                    },
                    onDisconnect = {
                        MacDiscoveryHub.stop()
                        PairedMacStore.clear(this)
                        ConnectionHub.activeClient?.close()
                        ConnectionHub.activeClient = null
                        isPairedState = false
                        isAuthExpiredState = false
                        pairedHostState = ""
                        pairedMacNameState = ""
                        nearbyMacState = null
                        addLog("Forgot paired MacBook")
                    },
                    onClearHistory = {
                        logsState.clear()
                    },
                    onCopyClip = { clipText ->
                        val cm = getSystemService(CLIPBOARD_SERVICE) as? android.content.ClipboardManager
                        cm?.setPrimaryClip(android.content.ClipData.newPlainText("TwoWay", clipText))
                        addLog("Copied clip to phone clipboard")
                    }
                )
            }
        }
    }

    private fun ensureDiscovery() {
        MacDiscoveryHub.onNearbyMacChanged = { mac ->
            runOnUiThread {
                nearbyMacState = mac
            }
        }
        MacDiscoveryHub.latestNearbyMac?.let { nearbyMacState = it }
        MacDiscoveryHub.ensureStarted(applicationContext)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleDeepLink(intent)
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionStates()
        ensureDiscovery()
    }

    private fun handleDeepLink(intent: Intent?) {
        when (intent?.action) {
            "com.twoway.app.ACTION_SEND_PHOTOS" -> {
                mediaPickerLauncher.launch(
                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageAndVideo)
                )
                return
            }
            "com.twoway.app.ACTION_SEND_FILES" -> {
                filePickerLauncher.launch(arrayOf("*/*"))
                return
            }
            "com.twoway.app.ACTION_SYNC_CLIPBOARD" -> {
                startActivity(Intent(this, ClipboardTrampolineActivity::class.java))
                return
            }
        }
        val uriStr = intent?.data?.toString() ?: return
        val parsed = PairingParser.parse(uriStr) ?: return
        connectWithParams(parsed, saveOnConnect = true)
    }

    private fun startQrScanner() {
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .build()
        val scanner = GmsBarcodeScanning.getClient(this, options)
        scanner.startScan()
            .addOnSuccessListener { barcode ->
                val raw = barcode.rawValue.orEmpty()
                val parsed = PairingParser.parse(raw)
                if (parsed != null) {
                    connectWithParams(parsed, saveOnConnect = true)
                } else {
                    addLog("QR is not a TwoWay pairing code")
                }
            }
            .addOnFailureListener { err ->
                addLog("QR scan unavailable (${err.localizedMessage}); use Paste URI")
            }
    }

    private fun connectWithParams(params: PairingParams, saveOnConnect: Boolean) {
        if (saveOnConnect) {
            PairedMacStore.save(this, params)
        }
        isAuthExpiredState = false
        pairedHostState = "${params.ip}:${params.port}"
        ConnectionHub.activeClient?.close()
        val client = DualLaneClient(applicationContext, params) { msg ->
            runOnUiThread { addLog(msg) }
        }
        ConnectionHub.activeClient = client
        client.connect()
        ensureDiscovery()
        runCatching { startForegroundService(Intent(this, SyncForegroundService::class.java)) }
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
        val pm = getSystemService(POWER_SERVICE) as? PowerManager
        hasBatteryUnrestrictedState = pm?.isIgnoringBatteryOptimizations(packageName) == true
        hasSmsPermissionState = ContextCompat.checkSelfPermission(this, Manifest.permission.SEND_SMS) ==
            PackageManager.PERMISSION_GRANTED
        val nm = getSystemService(NOTIFICATION_SERVICE) as? android.app.NotificationManager
        hasDndPolicyState = nm?.isNotificationPolicyAccessGranted == true
        hasRemoteTouchState = MirrorControlAccessibilityService.instance != null
        val cm = getSystemService(CONNECTIVITY_SERVICE) as? ConnectivityManager
        val caps = cm?.getNetworkCapabilities(cm.activeNetwork)
        isCellularOnlyState = caps != null &&
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
            MacDiscoveryHub.collectLocalLanAndHotspotIPv4s().isEmpty()
    }

    private fun sendPickedFiles(uris: List<Uri>) {
        val client = ConnectionHub.activeClient ?: PairedMacStore.load(this)?.let { saved ->
            connectWithParams(saved, saveOnConnect = false)
            ConnectionHub.activeClient
        }
        if (client == null) {
            addLog("Pair with your MacBook first to send files")
            return
        }
        client.sendFileUris(uris)
    }

    private fun addLog(line: String) {
        logsState.add(0, line)
        if (logsState.size > 60) {
            logsState.removeAt(logsState.lastIndex)
        }
    }

    override fun onDestroy() {
        MacDiscoveryHub.onNearbyMacChanged = null
        mediaAndBatteryObserver?.stop()
        super.onDestroy()
    }
}

@Composable
fun TwoWayLandingPage(
    logs: List<String>,
    recentClips: List<String>,
    transfers: List<FileTransferStatus>,
    isPaired: Boolean,
    isAuthExpired: Boolean,
    pairedHost: String,
    pairedMacName: String,
    hasNotificationAccess: Boolean,
    hasPostNotifications: Boolean,
    hasBatteryUnrestricted: Boolean,
    hasSmsPermission: Boolean,
    hasDndPolicy: Boolean,
    hasRemoteTouch: Boolean,
    onOpenAccessibilitySettings: () -> Unit,
    nearbyMac: NearbyMac?,
    pendingPinCode: String,
    pendingPinHost: String,
    photoPermissionRequired: Boolean,
    isCellularOnly: Boolean,
    availableUpdate: AppUpdateInfo?,
    updateCheckStatus: String,
    onCheckForUpdate: () -> Unit,
    onInstallUpdate: (AppUpdateInfo) -> Unit,
    onDismissUpdate: (AppUpdateInfo) -> Unit,
    onScanQr: () -> Unit,
    onReconnect: () -> Unit,
    onRequestPostNotifications: () -> Unit,
    onRequestSmsPermission: () -> Unit,
    onOpenDndSettings: () -> Unit,
    onToggleMirror: () -> Unit,
    onOpenNotificationAccess: () -> Unit,
    onOpenBatterySettings: () -> Unit,
    onStartService: () -> Unit,
    onTestTrampoline: () -> Unit,
    onPickAndSendPhotos: () -> Unit,
    onPickAndSendFile: () -> Unit,
    onConnectMac: (String) -> Unit,
    onPairNearbyMac: (NearbyMac) -> Unit,
    onRequestPhotoPermission: () -> Unit,
    onOpenHotspotSettings: () -> Unit,
    onDisconnect: () -> Unit,
    onClearHistory: () -> Unit,
    onCopyClip: (String) -> Unit
) {
    var showPasteUri by remember { mutableStateOf(false) }
    var showMacRemote by remember { mutableStateOf(false) }
    var pairUri by remember { mutableStateOf("") }
    var selectedTab by remember { mutableStateOf(0) } // 0 = Home, 1 = Modules, 2 = History
    val emerald = Color(0xFF10B981)

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        bottomBar = {
            NavigationBar(
                containerColor = MaterialTheme.colorScheme.surface,
                tonalElevation = 0.dp
            ) {
                listOf("Home", "Modules", if (logs.isEmpty()) "History" else "History (${logs.size})").forEachIndexed { idx, label ->
                    NavigationBarItem(
                        selected = selectedTab == idx,
                        onClick = { selectedTab = idx },
                        icon = {
                            BottomNavVectorIcon(
                                index = idx,
                                tint = if (selectedTab == idx) {
                                    MaterialTheme.colorScheme.onSecondaryContainer
                                } else {
                                    MaterialTheme.colorScheme.onSurfaceVariant
                                }
                            )
                        },
                        label = { Text(label, maxLines = 1) }
                    )
                }
            }
        }
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(horizontal = 20.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            // Compact Brand Header + Live Connection Pill
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    TwoWayBrandMark(modifier = Modifier.size(32.dp))
                    Column {
                        Text(
                            "TwoWay",
                            style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.Bold
                        )
                        Text(
                            "Android ↔ MacBook",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }

                val pillLabel = when {
                    isPaired -> "Connected"
                    pairedHost.isNotEmpty() -> "Searching..."
                    else -> "Not Paired"
                }
                val pillBg by animateColorAsState(
                    targetValue = if (isPaired) emerald.copy(alpha = 0.14f) else MaterialTheme.colorScheme.surfaceVariant,
                    animationSpec = tween(280),
                    label = "pillBg"
                )
                val pillBorder by animateColorAsState(
                    targetValue = if (isPaired) emerald.copy(alpha = 0.4f) else MaterialTheme.colorScheme.outline,
                    animationSpec = tween(280),
                    label = "pillBorder"
                )
                Surface(
                    shape = RoundedCornerShape(50),
                    color = pillBg,
                    border = BorderStroke(1.dp, pillBorder)
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)
                    ) {
                        PulsingStatusDot(
                            color = when {
                                isPaired -> emerald
                                pairedHost.isNotEmpty() -> Color(0xFFF59E0B)
                                else -> Color(0xFF94A3B8)
                            },
                            isPulsing = isPaired || pairedHost.isNotEmpty()
                        )
                        Text(
                            pillLabel,
                            style = MaterialTheme.typography.labelMedium,
                            color = if (isPaired) emerald else MaterialTheme.colorScheme.onSurfaceVariant
                        )
                    }
                }
            }

            AnimatedContent(
                targetState = selectedTab,
                modifier = Modifier.weight(1f),
                transitionSpec = {
                    fadeIn(tween(220)) togetherWith fadeOut(tween(160))
                },
                label = "tabTransition"
            ) { currentTab ->
            if (currentTab == 2) {
                Column(modifier = Modifier.fillMaxSize(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                if (recentClips.isNotEmpty()) {
                    Text("Recent Shared Clips", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                    recentClips.take(5).forEach { clip ->
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(10.dp),
                            color = MaterialTheme.colorScheme.surface,
                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    clip,
                                    style = MaterialTheme.typography.bodySmall,
                                    maxLines = 1,
                                    modifier = Modifier.weight(1f)
                                )
                                TextButton(onClick = { onCopyClip(clip) }, contentPadding = PaddingValues(horizontal = 8.dp)) {
                                    Text("Copy")
                                }
                            }
                        }
                    }
                }
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text("Sync History", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    if (logs.isNotEmpty()) {
                        TextButton(onClick = onClearHistory, contentPadding = PaddingValues(0.dp)) {
                            Text("Clear")
                        }
                    }
                }
                LazyColumn(
                    modifier = Modifier
                        .fillMaxSize()
                        .clip(RoundedCornerShape(14.dp))
                        .background(MaterialTheme.colorScheme.surfaceVariant)
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp)
                ) {
                    if (logs.isEmpty()) {
                        item {
                            Text(
                                "No sync history yet. Notifications, clipboard copies, files, and links you share will appear here.",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant
                            )
                        }
                    }
                    items(logs) { line ->
                        Surface(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(10.dp),
                            color = MaterialTheme.colorScheme.surface,
                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Text(
                                line,
                                style = MaterialTheme.typography.bodySmall,
                                modifier = Modifier.padding(horizontal = 12.dp, vertical = 10.dp)
                            )
                        }
                    }
                }
                }
                return@AnimatedContent
            }

            if (currentTab == 1) {
                Column(
                    modifier = Modifier
                        .fillMaxSize()
                        .verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(12.dp)
                ) {
                    // Permissions & Background Service Card
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Text(
                                if (hasNotificationAccess && hasPostNotifications) "✓ Permissions Ready" else "Setup Required",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            SetupRow("Notification Access", hasNotificationAccess, onOpenNotificationAccess)
                            SetupRow("Show Alerts", hasPostNotifications, onRequestPostNotifications)
                            SetupRow("Direct SMS from Mac", hasSmsPermission, onRequestSmsPermission)
                            SetupRow("Do Not Disturb (Silent Mode)", hasDndPolicy, onOpenDndSettings)
                            SetupRow("Remote Touch Control (Mirror)", hasRemoteTouch, onOpenAccessibilitySettings)
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                OutlinedButton(
                                    onClick = onOpenBatterySettings,
                                    modifier = Modifier.weight(1f),
                                    shape = RoundedCornerShape(10.dp)
                                ) { Text("Battery Unrestricted", style = MaterialTheme.typography.labelMedium) }
                                OutlinedButton(
                                    onClick = onStartService,
                                    modifier = Modifier.weight(1f),
                                    shape = RoundedCornerShape(10.dp)
                                ) { Text("Start Background", style = MaterialTheme.typography.labelMedium) }
                            }
                        }
                    }

                    // Sync Modules & App Filter Card
                    val ctx = LocalContext.current
                    var notifEnabled by remember { mutableStateOf(NotificationFilterStore.isNotificationsEnabled(ctx)) }
                    var clipEnabled by remember { mutableStateOf(NotificationFilterStore.isClipboardEnabled(ctx)) }
                    var mediaEnabled by remember { mutableStateOf(NotificationFilterStore.isMediaBatteryEnabled(ctx)) }
                    var otpEnabled by remember { mutableStateOf(NotificationFilterStore.isOtpAutoCopyEnabled(ctx)) }
                    var showFilter by remember { mutableStateOf(false) }
                    var seenApps by remember(showFilter) { mutableStateOf(NotificationFilterStore.getSeenApps(ctx)) }

                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                "Sync Modules",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            ModuleToggleRow("Notification Mirroring", notifEnabled) {
                                notifEnabled = it
                                NotificationFilterStore.setNotificationsEnabled(ctx, it)
                            }
                            ModuleToggleRow("Clipboard Sync", clipEnabled) {
                                clipEnabled = it
                                NotificationFilterStore.setClipboardEnabled(ctx, it)
                            }
                            ModuleToggleRow("Media & Battery Status", mediaEnabled) {
                                mediaEnabled = it
                                NotificationFilterStore.setMediaBatteryEnabled(ctx, it)
                            }
                            ModuleToggleRow("Auto-Copy OTP Codes", otpEnabled) {
                                otpEnabled = it
                                NotificationFilterStore.setOtpAutoCopyEnabled(ctx, it)
                            }
                            HorizontalDivider(color = MaterialTheme.colorScheme.outline, modifier = Modifier.padding(vertical = 4.dp))
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    "App Filter (${seenApps.size} apps)",
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontWeight = FontWeight.Medium
                                )
                                TextButton(
                                    onClick = {
                                        showFilter = !showFilter
                                        if (showFilter) seenApps = NotificationFilterStore.getSeenApps(ctx)
                                    },
                                    contentPadding = PaddingValues(0.dp)
                                ) {
                                    Text(if (showFilter) "Hide" else "Manage")
                                }
                            }
                            if (showFilter) {
                                if (seenApps.isEmpty()) {
                                    Text(
                                        "Apps will appear here automatically once they post a notification.",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                } else {
                                    seenApps.forEach { (pkg, label) ->
                                        var enabled by remember(pkg) { mutableStateOf(!NotificationFilterStore.isMuted(ctx, pkg)) }
                                        Row(
                                            modifier = Modifier.fillMaxWidth(),
                                            horizontalArrangement = Arrangement.SpaceBetween,
                                            verticalAlignment = Alignment.CenterVertically
                                        ) {
                                            Text(label, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
                                            Switch(
                                                checked = enabled,
                                                onCheckedChange = { checked ->
                                                    enabled = checked
                                                    NotificationFilterStore.setMuted(ctx, pkg, !checked)
                                                }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // App Updates Card
                    val appVersion = remember {
                        runCatching {
                            ctx.packageManager.getPackageInfo(ctx.packageName, 0).versionName ?: "1.0.0"
                        }.getOrDefault("1.0.0")
                    }
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(14.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("App Updates", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                Text(
                                    if (updateCheckStatus.isNotEmpty()) updateCheckStatus else "Version $appVersion",
                                    style = MaterialTheme.typography.bodySmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            OutlinedButton(onClick = onCheckForUpdate, shape = RoundedCornerShape(10.dp)) {
                                Text("Check")
                            }
                        }
                    }
                }
                return@AnimatedContent
            }

            // HOME TAB (currentTab == 0)
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(12.dp)
            ) {
                // Update Available Banner
                AnimatedVisibility(
                    visible = availableUpdate != null,
                    enter = fadeIn(tween(220)) + expandVertically(spring(stiffness = Spring.StiffnessMediumLow)),
                    exit = fadeOut(tween(160)) + shrinkVertically()
                ) {
                    availableUpdate?.let { update ->
                        OutlinedCard(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(14.dp),
                            colors = CardDefaults.outlinedCardColors(containerColor = emerald.copy(alpha = 0.12f)),
                            border = BorderStroke(1.dp, emerald.copy(alpha = 0.45f))
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(14.dp),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        "Update Available",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = emerald,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    Text(
                                        update.releaseName,
                                        style = MaterialTheme.typography.titleSmall,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    Text(
                                        "Tap Update to download the latest Android APK.",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    TextButton(onClick = { onDismissUpdate(update) }) {
                                        Text("Later")
                                    }
                                    Button(
                                        onClick = { onInstallUpdate(update) },
                                        shape = RoundedCornerShape(10.dp)
                                    ) {
                                        Text("Update")
                                    }
                                }
                            }
                        }
                    }
                }

                // First-Run 3-Step Setup Stepper
                AnimatedVisibility(
                    visible = !hasNotificationAccess || !hasPostNotifications || !hasBatteryUnrestricted,
                    enter = fadeIn(tween(220)) + expandVertically(),
                    exit = fadeOut(tween(160)) + shrinkVertically()
                ) {
                    val doneSteps = listOf(hasNotificationAccess, hasPostNotifications, hasBatteryUnrestricted).count { it }
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text("Quick Setup ($doneSteps/3)", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                Text("Required for reliable sync", style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            SetupRow("1. Notification Access", hasNotificationAccess, onOpenNotificationAccess)
                            SetupRow("2. Show Alerts", hasPostNotifications, onRequestPostNotifications)
                            SetupRow("3. Battery Unrestricted", hasBatteryUnrestricted, onOpenBatterySettings)
                        }
                    }
                }

                // 6-Digit Nearby PIN Prompt
                AnimatedVisibility(visible = pendingPinCode.isNotEmpty()) {
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = emerald.copy(alpha = 0.12f)),
                        border = BorderStroke(1.dp, emerald.copy(alpha = 0.45f))
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(14.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("Confirm on ${pendingPinHost.ifBlank { "MacBook" }}", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                Text("Tap Confirm on your Mac if this code matches:", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Text(
                                pendingPinCode,
                                style = MaterialTheme.typography.headlineSmall,
                                fontWeight = FontWeight.Bold,
                                color = emerald
                            )
                        }
                    }
                }

                // Photo Access Banner for Mac Recent Phone Photos Strip
                AnimatedVisibility(visible = isPaired && photoPermissionRequired) {
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(14.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("Recent Photos for Mac", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                Text("Allow photo access so your Mac can browse & pull recent camera photos.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            Button(onClick = onRequestPhotoPermission, shape = RoundedCornerShape(10.dp)) {
                                Text("Allow")
                            }
                        }
                    }
                }

                // Off Wi-Fi / Hotspot Quick-Toggle Prompt
                AnimatedVisibility(visible = !isPaired && pairedHost.isNotEmpty() && isCellularOnly) {
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth().padding(14.dp),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Column(modifier = Modifier.weight(1f)) {
                                Text("On Mobile Data", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                Text("Turn on Wi-Fi, Hotspot, or Tailscale VPN to reach your Mac.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            }
                            OutlinedButton(onClick = onOpenHotspotSettings, shape = RoundedCornerShape(10.dp)) {
                                Text("Network")
                            }
                        }
                    }
                }

                // Hero MacBook Card
                OutlinedCard(
                    modifier = Modifier.fillMaxWidth(),
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surface),
                    border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                ) {
                    Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (pairedHost.isNotEmpty()) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text(
                                        if (isPaired) "Connected MacBook" else "Previously Paired MacBook",
                                        style = MaterialTheme.typography.labelSmall,
                                        color = if (isPaired) emerald else MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                    Text(
                                        pairedMacName.ifBlank { "MacBook" },
                                        style = MaterialTheme.typography.titleMedium,
                                        fontWeight = FontWeight.SemiBold
                                    )
                                    Text(
                                        when {
                                            isPaired -> "Connected • Same Wi-Fi"
                                            isAuthExpired -> "Pairing expired — tap Nearby Mac or Scan QR to re-pair"
                                            else -> "Looking for your MacBook on Wi-Fi..."
                                        },
                                        style = MaterialTheme.typography.bodySmall,
                                        color = if (isAuthExpired) Color(0xFFDC2626) else MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    if (!isPaired) {
                                        TextButton(onClick = onReconnect) { Text("Reconnect") }
                                    }
                                    TextButton(onClick = onDisconnect) {
                                        Text("Forget", color = Color(0xFFDC2626))
                                    }
                                }
                            }
                        }

                        if (!isPaired) {
                            if (nearbyMac != null && pendingPinCode.isEmpty()) {
                                Surface(
                                    modifier = Modifier.fillMaxWidth(),
                                    shape = RoundedCornerShape(12.dp),
                                    color = emerald.copy(alpha = 0.12f),
                                    border = BorderStroke(1.dp, emerald.copy(alpha = 0.4f))
                                ) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth().padding(12.dp),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Column(modifier = Modifier.weight(1f)) {
                                            Text("Nearby MacBook Found", style = MaterialTheme.typography.labelSmall, color = emerald, fontWeight = FontWeight.SemiBold)
                                            Text("${nearbyMac.name} (${nearbyMac.ip})", style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold)
                                        }
                                        Button(
                                            onClick = { onPairNearbyMac(nearbyMac) },
                                            shape = RoundedCornerShape(10.dp)
                                        ) {
                                            Text("Tap to Pair")
                                        }
                                    }
                                }
                            }

                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Button(
                                    onClick = onScanQr,
                                    modifier = Modifier.weight(1f),
                                    shape = RoundedCornerShape(10.dp)
                                ) {
                                    Text("Scan Mac QR Code")
                                }
                                OutlinedButton(
                                    onClick = { showPasteUri = !showPasteUri },
                                    shape = RoundedCornerShape(10.dp)
                                ) {
                                    Text(if (showPasteUri) "Hide" else "Link / IP")
                                }
                            }

                            AnimatedVisibility(
                                visible = showPasteUri,
                                enter = fadeIn(tween(200)) + expandVertically(spring(stiffness = Spring.StiffnessMediumLow)),
                                exit = fadeOut(tween(150)) + shrinkVertically()
                            ) {
                                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                                    OutlinedTextField(
                                        value = pairUri,
                                        onValueChange = { pairUri = it },
                                        label = { Text("twoway://pair link or Tailscale/LAN IP") },
                                        singleLine = true,
                                        modifier = Modifier.fillMaxWidth(),
                                        shape = RoundedCornerShape(10.dp)
                                    )
                                    Button(
                                        onClick = { onConnectMac(pairUri) },
                                        modifier = Modifier.fillMaxWidth(),
                                        shape = RoundedCornerShape(10.dp)
                                    ) {
                                        Text("Connect")
                                    }
                                }
                            }
                        }
                    }
                }

                // 2x2 Bento Quick Actions
                Column(modifier = Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        BentoHomeTile(
                            title = "Send Photos",
                            subtitle = "Multi-select gallery",
                            accent = emerald,
                            onClick = onPickAndSendPhotos,
                            modifier = Modifier.weight(1f)
                        )
                        BentoHomeTile(
                            title = "Send Files",
                            subtitle = "Any document",
                            accent = MaterialTheme.colorScheme.onSurface,
                            onClick = onPickAndSendFile,
                            modifier = Modifier.weight(1f)
                        )
                    }
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        BentoHomeTile(
                            title = "Sync Clipboard",
                            subtitle = "Text & images",
                            accent = MaterialTheme.colorScheme.onSurface,
                            onClick = onTestTrampoline,
                            modifier = Modifier.weight(1f)
                        )
                        val permsOk = hasNotificationAccess && hasPostNotifications
                        BentoHomeTile(
                            title = "Permissions",
                            subtitle = if (permsOk) "All ready" else "Setup needed",
                            accent = if (permsOk) emerald else Color(0xFFF59E0B),
                            onClick = { selectedTab = 1 },
                            modifier = Modifier.weight(1f)
                        )
                    }
                    Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        BentoHomeTile(
                            title = "Mac Remote",
                            subtitle = if (showMacRemote) "Hide controls" else "Slides, trackpad & lock",
                            accent = emerald,
                            onClick = { showMacRemote = !showMacRemote },
                            modifier = Modifier.weight(1f)
                        )
                        BentoHomeTile(
                            title = "Lock Mac",
                            subtitle = "Sleep display now",
                            accent = Color(0xFFEF4444),
                            onClick = { ConnectionHub.activeClient?.sendRemoteInput("LOCK_MAC") },
                            modifier = Modifier.weight(1f)
                        )
                    }

                    AnimatedVisibility(visible = showMacRemote) {
                        OutlinedCard(
                            modifier = Modifier.fillMaxWidth(),
                            shape = RoundedCornerShape(14.dp),
                            colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                        ) {
                            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                Text("Slide Clicker & Trackpad", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                                OutlinedButton(
                                    onClick = onToggleMirror,
                                    modifier = Modifier.fillMaxWidth(),
                                    shape = RoundedCornerShape(10.dp)
                                ) {
                                    Text(if (ScreenMirrorService.isRunning) "Stop Screen Mirror" else "Mirror Phone Screen to Mac")
                                }
                                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    OutlinedButton(
                                        onClick = { ConnectionHub.activeClient?.sendRemoteInput("SLIDE_PREV") },
                                        modifier = Modifier.weight(1f),
                                        shape = RoundedCornerShape(10.dp)
                                    ) { Text("Prev") }
                                    Button(
                                        onClick = { ConnectionHub.activeClient?.sendRemoteInput("SLIDE_NEXT") },
                                        modifier = Modifier.weight(1f),
                                        shape = RoundedCornerShape(10.dp)
                                    ) { Text("Next") }
                                    OutlinedButton(
                                        onClick = { ConnectionHub.activeClient?.sendRemoteInput("SLIDE_START") },
                                        shape = RoundedCornerShape(10.dp)
                                    ) { Text("Start") }
                                    OutlinedButton(
                                        onClick = { ConnectionHub.activeClient?.sendRemoteInput("SLIDE_ESC") },
                                        shape = RoundedCornerShape(10.dp)
                                    ) { Text("Esc") }
                                }
                                Box(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .height(120.dp)
                                        .clip(RoundedCornerShape(12.dp))
                                        .background(MaterialTheme.colorScheme.surface)
                                        .pointerInput(Unit) {
                                            detectTapGestures(
                                                onTap = { ConnectionHub.activeClient?.sendRemoteInput("MOUSE_CLICK") }
                                            )
                                        }
                                        .pointerInput(Unit) {
                                            detectDragGestures { change, dragAmount ->
                                                change.consume()
                                                ConnectionHub.activeClient?.sendRemoteInput(
                                                    "MOUSE_MOVE",
                                                    dx = dragAmount.x.toDouble() * 1.4,
                                                    dy = dragAmount.y.toDouble() * 1.4
                                                )
                                            }
                                        },
                                    contentAlignment = Alignment.Center
                                ) {
                                    Text(
                                        "Drag to move Mac cursor • Tap to click",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant
                                    )
                                }
                            }
                        }
                    }
                }

                // File Transfers Card
                AnimatedVisibility(
                    visible = transfers.isNotEmpty(),
                    enter = fadeIn(tween(220)) + expandVertically(spring(stiffness = Spring.StiffnessMediumLow)),
                    exit = fadeOut(tween(180)) + shrinkVertically()
                ) {
                    val transferCtx = LocalContext.current
                    OutlinedCard(
                        modifier = Modifier.fillMaxWidth(),
                        shape = RoundedCornerShape(14.dp),
                        colors = CardDefaults.outlinedCardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
                    ) {
                        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                            Text(
                                "File Transfers (${transfers.size})",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold
                            )
                            transfers.forEach { t ->
                                val rawFrac = if (t.totalBytes > 0) {
                                    (t.bytesTransferred.toFloat() / t.totalBytes.toFloat()).coerceIn(0f, 1f)
                                } else {
                                    if (t.isDone) 1f else 0f
                                }
                                val animatedFrac by animateFloatAsState(
                                    targetValue = rawFrac,
                                    animationSpec = spring(stiffness = Spring.StiffnessLow),
                                    label = "transferFrac"
                                )
                                val pct = (rawFrac * 100f).toInt().coerceIn(0, 100)
                                val sentStr = Formatter.formatShortFileSize(transferCtx, t.bytesTransferred)
                                val totalStr = Formatter.formatShortFileSize(transferCtx, t.totalBytes)
                                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Text(
                                            "${t.direction}: ${t.fileName}",
                                            style = MaterialTheme.typography.bodySmall,
                                            fontWeight = FontWeight.Medium,
                                            modifier = Modifier.weight(1f),
                                            maxLines = 1
                                        )
                                        Text(
                                            if (t.isDone) t.statusText else "$pct% • $sentStr/$totalStr",
                                            style = MaterialTheme.typography.labelSmall,
                                            color = if (t.isError) Color(0xFFDC2626) else MaterialTheme.colorScheme.onSurfaceVariant
                                        )
                                        if (!t.isDone) {
                                            TextButton(
                                                onClick = { ConnectionHub.activeClient?.cancelTransfer(t.transferId) },
                                                contentPadding = PaddingValues(horizontal = 6.dp, vertical = 0.dp)
                                            ) {
                                                Text("✕", style = MaterialTheme.typography.labelSmall)
                                            }
                                        }
                                    }
                                    LinearProgressIndicator(
                                        progress = { animatedFrac },
                                        modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(3.dp))
                                    )
                                }
                            }
                        }
                    }
                }
            }
            }
        }
    }
}

@Composable
private fun PulsingStatusDot(color: Color, isPulsing: Boolean) {
    val transition = rememberInfiniteTransition(label = "statusPulse")
    val pulse by transition.animateFloat(
        initialValue = 0f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(
            animation = tween(1400),
            repeatMode = RepeatMode.Restart
        ),
        label = "pulseVal"
    )
    Box(modifier = Modifier.size(14.dp), contentAlignment = Alignment.Center) {
        if (isPulsing) {
            Box(
                modifier = Modifier
                    .size((8f + 6f * pulse).dp)
                    .clip(CircleShape)
                    .background(color.copy(alpha = 0.35f * (1f - pulse)))
            )
        }
        Box(
            modifier = Modifier
                .size(8.dp)
                .clip(CircleShape)
                .background(color)
        )
    }
}

@Composable
private fun BottomNavVectorIcon(index: Int, tint: Color) {
    Canvas(modifier = Modifier.size(20.dp)) {
        val w = size.width
        val h = size.height
        val stroke = Stroke(width = w * 0.095f, cap = StrokeCap.Round, join = StrokeJoin.Round)
        when (index) {
            0 -> {
                val p = Path().apply {
                    moveTo(w * 0.16f, h * 0.45f)
                    lineTo(w * 0.50f, h * 0.16f)
                    lineTo(w * 0.84f, h * 0.45f)
                    lineTo(w * 0.84f, h * 0.82f)
                    lineTo(w * 0.60f, h * 0.82f)
                    lineTo(w * 0.60f, h * 0.56f)
                    lineTo(w * 0.40f, h * 0.56f)
                    lineTo(w * 0.40f, h * 0.82f)
                    lineTo(w * 0.16f, h * 0.82f)
                    close()
                }
                drawPath(p, color = tint, style = stroke)
            }
            1 -> {
                drawLine(tint, Offset(w * 0.18f, h * 0.34f), Offset(w * 0.82f, h * 0.34f), strokeWidth = w * 0.095f, cap = StrokeCap.Round)
                drawLine(tint, Offset(w * 0.18f, h * 0.66f), Offset(w * 0.82f, h * 0.66f), strokeWidth = w * 0.095f, cap = StrokeCap.Round)
                drawCircle(tint, radius = w * 0.11f, center = Offset(w * 0.36f, h * 0.34f))
                drawCircle(tint, radius = w * 0.11f, center = Offset(w * 0.64f, h * 0.66f))
            }
            else -> {
                drawCircle(tint, radius = w * 0.36f, center = Offset(w * 0.5f, h * 0.5f), style = stroke)
                drawLine(tint, Offset(w * 0.5f, h * 0.32f), Offset(w * 0.5f, h * 0.52f), strokeWidth = w * 0.095f, cap = StrokeCap.Round)
                drawLine(tint, Offset(w * 0.5f, h * 0.52f), Offset(w * 0.65f, h * 0.60f), strokeWidth = w * 0.095f, cap = StrokeCap.Round)
            }
        }
    }
}

@Composable
private fun BentoHomeTile(
    title: String,
    subtitle: String,
    accent: Color,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    Surface(
        onClick = onClick,
        modifier = modifier,
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.surfaceVariant,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline)
    ) {
        Column(
            modifier = Modifier.padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            Text(
                title,
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface
            )
            Text(
                subtitle,
                style = MaterialTheme.typography.bodySmall,
                color = accent
            )
        }
    }
}

@Composable
private fun TwoWayBrandMark(modifier: Modifier = Modifier) {
    Canvas(modifier = modifier) {
        val w = size.width
        val h = size.height
        drawRoundRect(
            brush = Brush.linearGradient(listOf(Color(0xFF0F172A), Color(0xFF112233))),
            cornerRadius = CornerRadius(w * 0.24f, h * 0.24f)
        )
        val strokeW = w * 0.065f
        drawRoundRect(
            color = Color(0xFFF8FAFC),
            topLeft = Offset(w * 0.22f, h * 0.27f),
            size = Size(w * 0.22f, h * 0.46f),
            cornerRadius = CornerRadius(w * 0.06f, h * 0.06f),
            style = Stroke(width = strokeW)
        )
        drawRoundRect(
            brush = Brush.linearGradient(listOf(Color(0xFF34D399), Color(0xFF06B6D4))),
            topLeft = Offset(w * 0.52f, h * 0.27f),
            size = Size(w * 0.26f, h * 0.46f),
            cornerRadius = CornerRadius(w * 0.06f, h * 0.06f),
            style = Stroke(width = strokeW)
        )
        drawRoundRect(
            color = Color(0xFF34D399),
            topLeft = Offset(w * 0.37f, h * 0.46f),
            size = Size(w * 0.25f, h * 0.08f),
            cornerRadius = CornerRadius(h * 0.04f, h * 0.04f)
        )
    }
}

@Composable
private fun ModuleToggleRow(title: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(title, style = MaterialTheme.typography.bodyMedium)
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}

@Composable
private fun SetupRow(title: String, enabled: Boolean, onClick: () -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            if (enabled) "✓ $title" else "• $title",
            style = MaterialTheme.typography.bodyMedium,
            color = if (enabled) Color(0xFF10B981) else MaterialTheme.colorScheme.onSurface
        )
        if (!enabled) {
            TextButton(onClick = onClick, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp)) {
                Text("Enable")
            }
        }
    }
}
