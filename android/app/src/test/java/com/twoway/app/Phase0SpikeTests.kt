package com.twoway.app

import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.*
import org.junit.Test
import java.math.BigInteger
import java.security.KeyPairGenerator
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.X509TrustManager
import okhttp3.tls.HeldCertificate

class Phase0SpikeTests {

    @Test
    fun pairingParserAcceptsValidUriAndRejectsMalformed() {
        val fp = "a".repeat(64)
        val parsed = PairingParser.parse("twoway://pair?ip=192.168.1.50&port=54321&cert_sha256=$fp&nonce=abc123")
        assertNotNull(parsed)
        assertEquals("192.168.1.50", parsed!!.ip)
        assertEquals(54321, parsed.port)
        assertEquals(fp, parsed.certSha256)
        assertEquals("abc123", parsed.nonce)

        assertNull(PairingParser.parse("http://pair?ip=1.2.3.4&port=80&cert_sha256=$fp&nonce=1"))
        assertNull(PairingParser.parse("twoway://pair?ip=1.2.3.4&port=99999&cert_sha256=$fp&nonce=1"))
        assertNull(PairingParser.parse("twoway://pair?ip=1.2.3.4&port=80&cert_sha256=short&nonce=1"))
    }

    @Test
    fun pinnedLeafTrustManagerAcceptsMatchingAndRejectsMismatch() {
        val cert = HeldCertificate.Builder()
            .ecdsa256()
            .commonName("TwoWay Mac")
            .build()
        val x509 = cert.certificate
        val actualFp = PinnedLeafTrustManager.sha256Hex(x509.encoded)

        val goodTm = PinnedLeafTrustManager(actualFp)
        goodTm.checkServerTrusted(arrayOf(x509), "ECDHE_ECDSA")

        val badTm = PinnedLeafTrustManager("0".repeat(64))
        try {
            badTm.checkServerTrusted(arrayOf(x509), "ECDHE_ECDSA")
            fail("Expected CertificateException for mismatched fingerprint")
        } catch (_: CertificateException) {
            // Expected
        }
    }

    @Test
    fun okHttpTls13LoopbackWebSocketWithSelfSignedEcdsaP256() {
        val serverCert = HeldCertificate.Builder()
            .ecdsa256()
            .addSubjectAlternativeName("127.0.0.1")
            .commonName("TwoWay Mac")
            .build()
        val expectedFp = PinnedLeafTrustManager.sha256Hex(serverCert.certificate.encoded)

        val keyStore = java.security.KeyStore.getInstance(java.security.KeyStore.getDefaultType()).apply {
            load(null, null)
            setKeyEntry("server", serverCert.keyPair.private, charArrayOf(), arrayOf(serverCert.certificate))
        }
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore, charArrayOf())
        }
        val serverSsl = SSLContext.getInstance("TLSv1.3").apply {
            init(kmf.keyManagers, null, null)
        }

        val server = MockWebServer()
        server.useHttps(serverSsl.socketFactory, false)
        server.enqueue(MockResponse().withWebSocketUpgrade(object : WebSocketListener() {
            override fun onMessage(webSocket: WebSocket, text: String) {
                if (text == "PING") webSocket.send("PONG")
            }
        }))
        server.start()

        try {
            val client = PinnedTlsClientFactory.createClient(expectedFp)
            val request = okhttp3.Request.Builder()
                .url("https://127.0.0.1:${server.port}/ws/control")
                .build()

            val latch = CountDownLatch(1)
            var received: String? = null
            var tlsVersion: String? = null

            client.newWebSocket(request, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    tlsVersion = response.handshake?.tlsVersion?.javaName
                    webSocket.send("PING")
                }

                override fun onMessage(webSocket: WebSocket, text: String) {
                    received = text
                    latch.countDown()
                    webSocket.close(1000, "done")
                }
            })

            assertTrue("Timed out waiting for PONG", latch.await(5, TimeUnit.SECONDS))
            assertEquals("PONG", received)
            assertEquals("TLSv1.3", tlsVersion)
        } finally {
            runCatching { server.shutdown() }
        }
    }

    @Test
    fun wireCodecSerializesAndParsesNotificationAndFileOffer() {
        val notifJson = WireCodec.notificationEvent(
            sequenceId = 7,
            event = NotificationEventPayload(
                notificationKey = "k1",
                packageName = "com.whatsapp",
                appName = "WhatsApp",
                iconHash = "abc",
                title = "Alex",
                body = "Hey",
                actions = listOf(NotificationActionSpec("act_0", "Reply", true))
            )
        )
        val parsedNotif = WireCodec.parsePayloadType(notifJson)
        assertNotNull(parsedNotif)
        assertEquals("notification", parsedNotif!!.first)
        assertEquals("k1", parsedNotif.second.getString("notificationKey"))

        val offerJson = WireCodec.fileOffer(
            sequenceId = 8,
            offer = FileOfferPayload(
                transferId = "t1",
                fileName = "photo.jpg",
                fileSize = 1024,
                sha256Hash = "f".repeat(64)
            )
        )
        val parsedOffer = WireCodec.parsePayloadType(offerJson)
        assertNotNull(parsedOffer)
        assertEquals("fileOffer", parsedOffer!!.first)
        assertEquals("photo.jpg", parsedOffer.second.getString("fileName"))

        val photosJson = WireCodec.recentPhotosResponse(
            sequenceId = 9,
            photos = org.json.JSONArray().apply {
                put(org.json.JSONObject().apply {
                    put("id", "42")
                    put("fileName", "IMG_42.jpg")
                    put("mimeType", "image/jpeg")
                    put("fileSize", 2048)
                    put("dateTakenMs", 1700000000000L)
                    put("thumbnailBase64", "AAAA")
                })
            },
            permissionRequired = false
        )
        val parsedPhotos = WireCodec.parsePayloadType(photosJson)
        assertNotNull(parsedPhotos)
        assertEquals("recentPhotosResponse", parsedPhotos!!.first)
        assertEquals(false, parsedPhotos.second.getBoolean("permissionRequired"))
        assertEquals(1, parsedPhotos.second.getJSONArray("photos").length())

        assertEquals("482910", NotificationBridgeService.extractOtpCode("Bank", "Your verification code is 482910"))
        assertNull(NotificationBridgeService.extractOtpCode("John", "Meet me at 1230 today"))
        assertEquals("192.168.43", MacDiscoveryHub.subnetPrefix24("192.168.43.1"))
    }

    @Test
    fun edgeCasesUpdaterOtpHotspotAndRemoteInput() {
        // 1) AppUpdateChecker: draft skipped, multi-digit semver, fallback to html_url when no .apk
        val arrayJson = """
            [
              {"tag_name": "v9.9.9", "draft": true, "html_url": "https://example.com/draft"},
              {"tag_name": "v1.10.0-alpha", "draft": false, "html_url": "https://example.com/rel", "published_at": "2026-12-22T00:00:00Z", "assets": []}
            ]
        """.trimIndent()
        val parsed = AppUpdateChecker.parseLatestRelease(arrayJson, "1.0.1-alpha", 0L)
        assertNotNull(parsed)
        assertEquals("v1.10.0-alpha", parsed!!.versionTag)
        assertEquals("https://example.com/rel", parsed.downloadUrl)
        assertNull(AppUpdateChecker.parseLatestRelease(arrayJson, "2.0.0-alpha", 0L))

        // 2) OTP extraction edge cases (4-digit, 8-digit, non-OTP numbers ignored)
        assertEquals("9182", NotificationBridgeService.extractOtpCode("Auth", "Your 2FA PIN is 9182"))
        assertEquals("87654321", NotificationBridgeService.extractOtpCode("Login", "One-time passcode: 87654321"))
        assertNull(NotificationBridgeService.extractOtpCode("Invoice", "Amount due 45000 INR"))

        // 3) Hotspot subnet prefix invalid / IPv6 cases
        assertNull(MacDiscoveryHub.subnetPrefix24("fe80::1"))
        assertNull(MacDiscoveryHub.subnetPrefix24("not-an-ip"))

        // 4) RemoteInput and MediaState with artwork/duration
        val remoteJson = WireCodec.remoteInput(12, "MOUSE_MOVE", dx = 8.5, dy = -3.0)
        val parsedRemote = WireCodec.parsePayloadType(remoteJson)
        assertEquals("remoteInput", parsedRemote?.first)
        assertEquals("MOUSE_MOVE", parsedRemote?.second?.getString("action"))

        val mediaJson = WireCodec.mediaState(13, "Track", "Band", true, 1000L, durationMs = 120000L, artworkBase64 = "AQID")
        val parsedMedia = WireCodec.parsePayloadType(mediaJson)
        assertEquals("media", parsedMedia?.first)
        assertEquals(120000L, parsedMedia?.second?.getLong("durationMs"))
        assertEquals("AQID", parsedMedia?.second?.getString("artworkBase64"))

        val mirrorJson = WireCodec.screenMirrorState(14, isActive = true, width = 540, height = 1200, message = "Live (540x1200)")
        val parsedMirror = WireCodec.parsePayloadType(mirrorJson)
        assertEquals("screenMirrorState", parsedMirror?.first)
        assertEquals(true, parsedMirror?.second?.getBoolean("isActive"))
        assertEquals(540, parsedMirror?.second?.getInt("width"))

        // 5) Mirror input & failure/error paths
        val tapJson = """{"sequenceId":15,"payload":{"mirrorInput":{"_0":{"action":"TAP","x":0.25,"y":0.75}}}}"""
        val parsedTap = WireCodec.parsePayloadType(tapJson)
        assertEquals("mirrorInput", parsedTap?.first)
        assertEquals("TAP", parsedTap?.second?.getString("action"))
        assertEquals(0.25, parsedTap?.second?.getDouble("x") ?: -1.0, 0.001)

        val swipeJson = """{"sequenceId":16,"payload":{"mirrorInput":{"_0":{"action":"SWIPE","x":0.1,"y":0.9,"x2":0.1,"y2":0.2,"durationMs":220}}}}"""
        val parsedSwipe = WireCodec.parsePayloadType(swipeJson)
        assertEquals("SWIPE", parsedSwipe?.second?.getString("action"))
        assertEquals(220, parsedSwipe?.second?.getInt("durationMs"))

        val errMirrorJson = WireCodec.screenMirrorState(17, isActive = false, message = "Capture permission denied")
        val parsedErrMirror = WireCodec.parsePayloadType(errMirrorJson)
        assertEquals(false, parsedErrMirror?.second?.getBoolean("isActive"))
        assertEquals("Capture permission denied", parsedErrMirror?.second?.getString("message"))

        assertNull(AppUpdateChecker.parseLatestRelease("[]", "1.0.1-alpha", 0L))
        assertNull(AppUpdateChecker.parseLatestRelease("not-json", "1.0.1-alpha", 0L))
    }

    @Test
    fun edgeCasesMalformedPayloadsSha256AndUriNormalization() {
        // Uppercase SHA-256 hex in URI normalizes to lowercase
        val upperFp = "A".repeat(64)
        val normalized = PairingParser.parse("twoway://pair?ip=10.0.0.5&port=8080&cert_sha256=$upperFp&nonce=n1")
        assertNotNull(normalized)
        assertEquals("a".repeat(64), normalized!!.certSha256)

        // Port 0 and missing nonce rejected
        assertNull(PairingParser.parse("twoway://pair?ip=10.0.0.5&port=0&cert_sha256=$upperFp&nonce=n1"))
        assertNull(PairingParser.parse("twoway://pair?ip=10.0.0.5&port=8080&cert_sha256=$upperFp"))

        // Malformed WireCodec JSON returns null safely
        assertNull(WireCodec.parsePayloadType("{not-json"))
        assertNull(WireCodec.parsePayloadType("{}"))

        // Known SHA-256 test vector for "abc"
        assertEquals(
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            DualLaneClient.sha256Hex("abc".toByteArray())
        )
    }

    @Test
    fun phase2ClipboardEchoSuppressionAndWireModels() {
        val suppressor = ClipboardEchoSuppressor(cooldownMs = 2000L)
        val hash = ClipboardEchoSuppressor.fnv1a64("hello-mac")
        assertFalse(suppressor.shouldSuppressOutbound(hash, nowMs = 1000L))
        suppressor.recordInbound(hash, nowMs = 1000L)
        assertTrue(suppressor.shouldSuppressOutbound(hash, nowMs = 1500L))
        assertFalse(suppressor.shouldSuppressOutbound(hash, nowMs = 3500L))

        val clipJson = WireCodec.clipboard(sequenceId = 1, text = "hello", contentHash = hash)
        val parsedClip = WireCodec.parsePayloadType(clipJson)
        assertNotNull(parsedClip)
        assertEquals("clipboard", parsedClip!!.first)
        assertEquals("hello", parsedClip.second.getString("text"))

        val batJson = WireCodec.batteryStatus(sequenceId = 2, levelPercent = 91, isCharging = true, networkType = "wifi")
        val parsedBat = WireCodec.parsePayloadType(batJson)
        assertEquals("battery", parsedBat!!.first)
        assertEquals(91, parsedBat.second.getInt("levelPercent"))

        val mediaJson = WireCodec.mediaState(sequenceId = 3, title = "Track", artist = "Artist", isPlaying = true)
        val parsedMedia = WireCodec.parsePayloadType(mediaJson)
        assertEquals("media", parsedMedia!!.first)
        assertEquals("Track", parsedMedia.second.getString("title"))
    }

    @Test
    fun phase3And4OfflineQueueOemWizardSdpSignerAndBilling() {
        // 1. OfflineQueue differentiated TTL (3m low vs 15m high) and 50-item cap
        val queue = OfflineQueue(maxItems = 3)
        queue.enqueue("low1", "{}", QueuePriority.LOW, nowMs = 0L)
        queue.enqueue("high1", "{}", QueuePriority.HIGH, nowMs = 0L)
        // After 4 minutes: low1 expired, high1 still valid
        val drained = queue.drainValid(nowMs = 4 * 60 * 1000L)
        assertEquals(1, drained.size)
        assertEquals("high1", drained[0].key)

        // 2. OEM Battery Wizard detects major vendors
        assertTrue(OemBatteryWizard.guideFor("Samsung").vendor.contains("Samsung"))
        assertTrue(OemBatteryWizard.guideFor("Xiaomi").vendor.contains("Xiaomi"))
        assertTrue(OemBatteryWizard.guideFor("Google").steps.isNotEmpty())

        // 3. ECDSA P-256 SDP Signer
        val kpg = KeyPairGenerator.getInstance("EC")
        kpg.initialize(ECGenParameterSpec("secp256r1"))
        val kp = kpg.generateKeyPair()
        val sdp = "v=0\r\na=fingerprint:sha-256 AA:BB\r\n"
        val sig = AndroidSdpSigner.sign(sdp, kp)
        assertTrue(AndroidSdpSigner.verify(sdp, sig, kp.public))
        assertFalse(AndroidSdpSigner.verify("$sdp-tampered", sig, kp.public))

        // 4. Content-free FCM wake & PlayBillingManager
        assertTrue(FcmWakeHandler.isContentFreeWake(mapOf("type" to "wake")))
        assertFalse(FcmWakeHandler.isContentFreeWake(mapOf("type" to "wake", "body" to "leaked")))
        val billing = PlayBillingManager()
        assertFalse(billing.isPro)
        billing.updateFromRevenueCat(setOf("pro"))
        assertTrue(billing.isPro)

        // 5. WireCodec CallEvent & SyncDigest
        val callJson = WireCodec.callEvent(10, "c1", "RINGING", "Mom", "+1555")
        assertEquals("callEvent", WireCodec.parsePayloadType(callJson)!!.first)
        val digestJson = WireCodec.syncDigest(11, listOf("k1", "k2"))
        assertEquals("syncDigest", WireCodec.parsePayloadType(digestJson)!!.first)

        // 6. ProcessTextHelper (ACTION_PROCESS_TEXT "Copy to Mac" selection menu) edge cases
        assertNull(ProcessTextHelper.prepareForSync(null))
        assertNull(ProcessTextHelper.prepareForSync(""))
        assertNull(ProcessTextHelper.prepareForSync("   \n\t  "))
        assertNull(ProcessTextHelper.prepareForSync("MyP@ssw0rd!9")) // Password heuristic skipped

        val url = "https://github.com/reveuse12/two-way?tab=readme&x=1"
        val preparedUrl = ProcessTextHelper.prepareForSync(url)
        assertNotNull(preparedUrl)
        assertEquals(url, preparedUrl!!.first)

        // Multi-line + emoji preserved verbatim
        val multi = "Hey 👋\nMeet at 5pm"
        val preparedMulti = ProcessTextHelper.prepareForSync(multi)
        assertNotNull(preparedMulti)
        assertEquals(multi, preparedMulti!!.first)

        // Large 50 KB payload hashes deterministically
        val large = "A".repeat(50_000)
        val p1 = ProcessTextHelper.prepareForSync(large)
        val p2 = ProcessTextHelper.prepareForSync(large)
        assertNotNull(p1)
        assertEquals(p1!!.second, p2!!.second)

        // Echo suppression cooldown after ProcessText records inbound hash
        val suppressor = ClipboardEchoSuppressor(cooldownMs = 2000L)
        suppressor.recordInbound(p1.second, nowMs = 5000L)
        assertTrue(suppressor.shouldSuppressOutbound(p1.second, nowMs = 5500L))
        assertFalse(suppressor.shouldSuppressOutbound(p1.second, nowMs = 7500L))
    }

    @Test
    fun notificationActionEnvelopeDispatchesQuickReplyFromMac() {
        val logs = mutableListOf<String>()
        val client = DualLaneClient(
            context = null,
            params = PairingParams("127.0.0.1", 8899, "a".repeat(64), "nonce"),
            onLog = { logs.add(it) }
        )
        var capturedKey: String? = null
        var capturedAction: String? = null
        var capturedReply: String? = null
        val prevHook = SpikeState.onExecuteNotificationAction
        try {
            SpikeState.onExecuteNotificationAction = { notifKey, actionKey, replyText ->
                capturedKey = notifKey
                capturedAction = actionKey
                capturedReply = replyText
                true
            }
            val swiftEncodedJson = WireCodec.encodeEnvelope(
                sequenceId = 42,
                payloadKey = "notificationAction",
                payloadObj = org.json.JSONObject().apply {
                    put("notificationKey", "0|com.whatsapp|1|tag|1000")
                    put("actionKey", "act_1")
                    put("replyText", "On my way!")
                }
            )
            val dummyWs = object : WebSocket {
                override fun request() = okhttp3.Request.Builder().url("https://127.0.0.1:8899/").build()
                override fun queueSize() = 0L
                override fun send(text: String) = true
                override fun send(bytes: okio.ByteString) = true
                override fun close(code: Int, reason: String?) = true
                override fun cancel() {}
            }
            client.handleControlText(dummyWs, swiftEncodedJson)
            assertEquals("0|com.whatsapp|1|tag|1000", capturedKey)
            assertEquals("act_1", capturedAction)
            assertEquals("On my way!", capturedReply)
            assertTrue(logs.contains("Sent reply from Mac: \"On my way!\""))

            var dismissedKey: String? = null
            val prevDismiss = SpikeState.onDismissNotification
            try {
                SpikeState.onDismissNotification = { k -> dismissedKey = k }
                val dismissJson = WireCodec.encodeEnvelope(
                    sequenceId = 43,
                    payloadKey = "notificationDismissed",
                    payloadObj = org.json.JSONObject().apply {
                        put("notificationKey", "0|com.whatsapp|1|tag|1000")
                    }
                )
                client.handleControlText(dummyWs, dismissJson)
                assertEquals("0|com.whatsapp|1|tag|1000", dismissedKey)
            } finally {
                SpikeState.onDismissNotification = prevDismiss
            }
        } finally {
            SpikeState.onExecuteNotificationAction = prevHook
            client.close()
        }
    }

    @Test
    fun appUpdateCheckerDetectsNewerTagAndNewerAssetBuild() {
        val sampleJson = """
            {
              "tag_name": "v1.0.1",
              "name": "TwoWay v1.0.1",
              "html_url": "https://github.com/reveuse12/two-way/releases/tag/v1.0.1",
              "published_at": "2026-12-07T08:00:00Z",
              "assets": [
                {
                  "name": "TwoWay-v1.0.1-android.apk",
                  "updated_at": "2026-12-07T08:00:10Z",
                  "browser_download_url": "https://github.com/reveuse12/two-way/releases/download/v1.0.1/TwoWay-v1.0.1-android.apk"
                }
              ]
            }
        """.trimIndent()

        // 1. Newer tag triggers update
        val newerTag = AppUpdateChecker.parseLatestRelease(sampleJson, "1.0.0-alpha", 1796630410000L)
        assertNotNull(newerTag)
        assertEquals("v1.0.1", newerTag!!.versionTag)
        assertTrue(newerTag.downloadUrl.endsWith(".apk"))

        // 2. Same tag within 5-min grace window does NOT trigger false update
        val sameTagJson = sampleJson.replace("v1.0.1", "v1.0.0-alpha")
        val assetMs = java.time.Instant.parse("2026-12-07T08:00:10Z").toEpochMilli()
        assertNull(AppUpdateChecker.parseLatestRelease(sameTagJson, "1.0.0-alpha", assetMs - 60_000L))

        // 3. Same tag uploaded >5 min after local build DOES trigger update
        val newerAlpha = AppUpdateChecker.parseLatestRelease(sameTagJson, "1.0.0-alpha", assetMs - 10 * 60_000L)
        assertNotNull(newerAlpha)
    }
}
