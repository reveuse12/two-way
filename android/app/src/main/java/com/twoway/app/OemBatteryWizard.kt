package com.twoway.app

import android.os.Build

data class OemBatteryGuide(
    val vendor: String,
    val steps: List<String>
)

object OemBatteryWizard {
    fun guideFor(manufacturer: String = Build.MANUFACTURER.orEmpty()): OemBatteryGuide {
        val norm = manufacturer.trim().lowercase()
        return when {
            norm.contains("samsung") -> OemBatteryGuide(
                vendor = "Samsung (One UI)",
                steps = listOf(
                    "Open App Info > Battery > select 'Unrestricted'.",
                    "Settings > Battery > Background usage limits > add TwoWay to 'Never sleeping apps'."
                )
            )
            norm.contains("xiaomi") || norm.contains("redmi") || norm.contains("poco") -> OemBatteryGuide(
                vendor = "Xiaomi (HyperOS / MIUI)",
                steps = listOf(
                    "Open App Info > Autostart > enable Background Autostart.",
                    "Open App Info > Battery saver > select 'No restrictions'."
                )
            )
            norm.contains("oppo") || norm.contains("realme") || norm.contains("oneplus") -> OemBatteryGuide(
                vendor = "Oppo / Realme / OnePlus (ColorOS / OxygenOS)",
                steps = listOf(
                    "Open App Info > Battery usage > allow 'Foreground & Background activity'.",
                    "Enable 'Allow auto-launch' in App Management."
                )
            )
            norm.contains("vivo") || norm.contains("iqoo") -> OemBatteryGuide(
                vendor = "Vivo (Funtouch OS)",
                steps = listOf(
                    "Open Settings > Battery > Background power consumption management > allow 'High background power usage'."
                )
            )
            else -> OemBatteryGuide(
                vendor = "Standard Android",
                steps = listOf(
                    "Open App Info > App battery usage > select 'Unrestricted'."
                )
            )
        }
    }
}
