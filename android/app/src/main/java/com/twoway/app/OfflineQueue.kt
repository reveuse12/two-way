package com.twoway.app

enum class QueuePriority(val ttlMs: Long) {
    HIGH(15 * 60 * 1000L), // 15 min for calls & direct messages
    LOW(3 * 60 * 1000L)    // 3 min for general alerts
}

data class QueuedItem(
    val key: String,
    val payloadJson: String,
    val priority: QueuePriority,
    val enqueuedAtMs: Long
)

class OfflineQueue(private val maxItems: Int = 50) {
    private val items = ArrayDeque<QueuedItem>()

    @Synchronized
    fun enqueue(key: String, payloadJson: String, priority: QueuePriority, nowMs: Long = System.currentTimeMillis()) {
        pruneExpired(nowMs)
        items.removeAll { it.key == key }
        if (items.size >= maxItems) {
            items.removeFirst()
        }
        items.addLast(QueuedItem(key, payloadJson, priority, nowMs))
    }

    @Synchronized
    fun drainValid(nowMs: Long = System.currentTimeMillis()): List<QueuedItem> {
        pruneExpired(nowMs)
        val result = items.toList()
        items.clear()
        return result
    }

    @Synchronized
    fun size(nowMs: Long = System.currentTimeMillis()): Int {
        pruneExpired(nowMs)
        return items.size
    }

    private fun pruneExpired(nowMs: Long) {
        while (items.isNotEmpty() && (nowMs - items.first().enqueuedAtMs) > items.first().priority.ttlMs) {
            items.removeFirst()
        }
        items.removeAll { (nowMs - it.enqueuedAtMs) > it.priority.ttlMs }
    }
}
