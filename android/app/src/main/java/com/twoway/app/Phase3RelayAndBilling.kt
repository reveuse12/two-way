package com.twoway.app

import java.security.KeyPair
import java.security.PublicKey
import java.security.Signature

object AndroidSdpSigner {
    fun sign(sdp: String, keyPair: KeyPair): ByteArray {
        val sig = Signature.getInstance("SHA256withECDSA")
        sig.initSign(keyPair.private)
        sig.update(sdp.toByteArray(Charsets.UTF_8))
        return sig.sign()
    }

    fun verify(sdp: String, signature: ByteArray, peerPublicKey: PublicKey): Boolean {
        val sig = Signature.getInstance("SHA256withECDSA")
        sig.initVerify(peerPublicKey)
        sig.update(sdp.toByteArray(Charsets.UTF_8))
        return sig.verify(signature)
    }
}

class PlayBillingManager {
    var isPro: Boolean = false
        private set

    fun updateFromRevenueCat(activeEntitlements: Set<String>) {
        isPro = activeEntitlements.contains("pro")
    }
}

object FcmWakeHandler {
    fun isContentFreeWake(data: Map<String, String>): Boolean =
        data["type"] == "wake" && data.size == 1
}
