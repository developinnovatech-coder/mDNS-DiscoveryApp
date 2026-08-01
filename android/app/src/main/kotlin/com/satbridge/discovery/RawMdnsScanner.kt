package com.satbridge.discovery

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.EventChannel
import java.net.DatagramPacket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.SocketTimeoutException
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.random.Random

private const val MDNS_ADDRESS = "224.0.0.251"
private const val MDNS_PORT = 5353
private const val LOG_TAG = "SatBridgeMdns"
private const val DNS_SD_ENUM_SERVICE = "_services._dns-sd._udp.local"

private const val DNS_TYPE_A = 1
private const val DNS_TYPE_PTR = 12
private const val DNS_TYPE_TXT = 16
private const val DNS_TYPE_AAAA = 28
private const val DNS_TYPE_SRV = 33

internal class RawMdnsScanner(
    private val context: Context,
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val running = AtomicBoolean(false)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var workerThread: Thread? = null

    @Volatile
    private var socket: MulticastSocket? = null

    @Volatile
    private var stopNotified: Boolean = false

    fun setEventSink(sink: EventChannel.EventSink?) {
        eventSink = sink
    }

    fun startScan(serviceTypes: List<String>, timeoutMs: Int) {
        stopScan(notify = false)
        stopNotified = false

        val requestedTypes = serviceTypes
            .map(::normalizeServiceType)
            .filter { it.isNotEmpty() }
            .distinct()

        if (requestedTypes.isEmpty()) {
            emit(
                mapOf(
                    "event" to "scanError",
                    "message" to "Aucun service mDNS cible",
                ),
            )
            return
        }

        val boundedTimeoutMs = timeoutMs.coerceIn(4000, 15000)
        running.set(true)
        workerThread = Thread(
            { runScan(requestedTypes, boundedTimeoutMs) },
            "satbridge-raw-mdns",
        ).also { it.start() }
    }

    fun stopScan(notify: Boolean = true) {
        val wasRunning = running.getAndSet(false)
        socket?.close()
        socket = null
        workerThread?.interrupt()
        workerThread = null

        if (notify && wasRunning) {
            stopNotified = true
            emit(mapOf("event" to "scanStopped"))
        }
    }

    private fun runScan(serviceTypes: List<String>, timeoutMs: Int) {
        val aggregator = MdnsAggregate(serviceTypes)
        var completed = false
        var multicastLock: WifiManager.MulticastLock? = null

        try {
            multicastLock = acquireMulticastLock()

            val group = InetAddress.getByName(MDNS_ADDRESS)
            val mdnsSocket = MulticastSocket(null).apply {
                reuseAddress = true
                soTimeout = 250
                bind(InetSocketAddress(MDNS_PORT))
                @Suppress("DEPRECATION")
                joinGroup(group)
            }
            socket = mdnsSocket

            emit(
                mapOf(
                    "event" to "scanStarted",
                    "serviceTypes" to serviceTypes.map(::shortServiceType),
                    "timeoutMs" to timeoutMs,
                ),
            )
            Log.i(
                LOG_TAG,
                "scan started types=${serviceTypes.joinToString()} timeoutMs=$timeoutMs",
            )

            val queries = (listOf(DNS_SD_ENUM_SERVICE) + serviceTypes)
                .distinct()
                .map { buildPtrQuery(it) }
            repeat(3) {
                sendQueries(mdnsSocket, group, queries)
                if (it < 2) {
                    Thread.sleep(120)
                }
            }

            val startedAt = System.currentTimeMillis()
            val deadline = startedAt + timeoutMs
            var resent = false
            val buffer = ByteArray(2048)

            while (running.get() && System.currentTimeMillis() < deadline) {
                if (!resent && System.currentTimeMillis() - startedAt > timeoutMs / 2) {
                    sendQueries(mdnsSocket, group, queries)
                    resent = true
                }

                try {
                    val packet = DatagramPacket(buffer, buffer.size)
                    mdnsSocket.receive(packet)
                    val changed = aggregator.ingest(
                        packet.data.copyOf(packet.length),
                        packet.address.hostAddress ?: "",
                    )
                    if (changed) {
                        val snapshots = aggregator.snapshots()
                        Log.d(
                            LOG_TAG,
                            "snapshot packets=${aggregator.packetsSeen} services=${snapshots.size} names=${
                                snapshots.joinToString { "${it["type"]}:${it["name"]}" }
                            }",
                        )
                        emit(
                            mapOf(
                                "event" to "snapshot",
                                "services" to snapshots,
                                "packetsSeen" to aggregator.packetsSeen,
                            ),
                        )
                    }
                } catch (_: SocketTimeoutException) {
                    // Continue until the deadline is reached.
                }
            }

            completed = true
            emit(
                mapOf(
                    "event" to "scanCompleted",
                    "serviceCount" to aggregator.snapshots().size,
                    "packetsSeen" to aggregator.packetsSeen,
                ),
            )
            Log.i(
                LOG_TAG,
                "scan completed packets=${aggregator.packetsSeen} services=${aggregator.snapshots().size}",
            )
            stopNotified = false
        } catch (error: Exception) {
            if (running.get()) {
                Log.e(LOG_TAG, "scan error", error)
                emit(
                    mapOf(
                        "event" to "scanError",
                        "message" to (error.message ?: error.javaClass.simpleName),
                    ),
                )
            }
        } finally {
            running.set(false)
            try {
                socket?.let {
                    @Suppress("DEPRECATION")
                    it.leaveGroup(InetAddress.getByName(MDNS_ADDRESS))
                    it.close()
                }
            } catch (_: Exception) {
            }
            socket = null
            multicastLock?.let {
                if (it.isHeld) {
                    it.release()
                }
            }
            workerThread = null

            if (!completed && !stopNotified) {
                Log.i(LOG_TAG, "scan stopped before completion")
                emit(mapOf("event" to "scanStopped"))
            }
            stopNotified = false
        }
    }

    private fun acquireMulticastLock(): WifiManager.MulticastLock? {
        val wifiManager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            ?: return null
        return wifiManager.createMulticastLock("satbridge-raw-mdns").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun sendQueries(
        mdnsSocket: MulticastSocket,
        group: InetAddress,
        queries: List<ByteArray>,
    ) {
        for (payload in queries) {
            val datagram = DatagramPacket(payload, payload.size, group, MDNS_PORT)
            mdnsSocket.send(datagram)
        }
    }

    private fun emit(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(payload)
        }
    }
}

private class MdnsAggregate(
    private val requestedTypes: List<String>,
) {
    private val ptrByService = LinkedHashMap<String, LinkedHashSet<String>>()
    private val srvByInstance = LinkedHashMap<String, SrvRecord>()
    private val txtByInstance = LinkedHashMap<String, LinkedHashMap<String, String>>()
    private val addressesByHost = LinkedHashMap<String, LinkedHashSet<String>>()
    private val displayNames = LinkedHashMap<String, String>()
    private val ttlByName = LinkedHashMap<String, Int>()
    private val lastSeenByInstance = LinkedHashMap<String, Long>()

    var packetsSeen: Int = 0
        private set

    fun ingest(packet: ByteArray, sourceIp: String): Boolean {
        packetsSeen += 1
        val records = parseDnsPacket(packet)
        var changed = false

        for (record in records) {
            val nameKey = canonicalName(record.name)
            ttlByName[nameKey] = record.ttl
            displayNames.putIfAbsent(nameKey, stripTrailingDot(record.name))

            when (record.type) {
                DNS_TYPE_PTR -> {
                    val target = record.ptrTarget ?: continue
                    val targetKey = canonicalName(target)
                    val instances = ptrByService.getOrPut(nameKey) { linkedSetOf() }
                    val added = instances.add(targetKey)
                    displayNames.putIfAbsent(targetKey, stripTrailingDot(target))
                    changed = changed || added
                    if (requestedTypes.contains(nameKey)) {
                        lastSeenByInstance[targetKey] = System.currentTimeMillis()
                    }
                }

                DNS_TYPE_SRV -> {
                    val target = record.srvTarget ?: continue
                    val srvRecord = SrvRecord(
                        port = record.srvPort ?: 0,
                        target = canonicalName(target),
                    )
                    if (srvByInstance[nameKey] != srvRecord) {
                        srvByInstance[nameKey] = srvRecord
                        changed = true
                    }
                    displayNames.putIfAbsent(srvRecord.target, stripTrailingDot(target))
                    lastSeenByInstance[nameKey] = System.currentTimeMillis()
                }

                DNS_TYPE_TXT -> {
                    val incoming = LinkedHashMap(record.txtEntries)
                    val current = txtByInstance.getOrPut(nameKey) { linkedMapOf() }
                    if (current != incoming) {
                        txtByInstance[nameKey] = incoming
                        changed = true
                    }
                    lastSeenByInstance[nameKey] = System.currentTimeMillis()
                }

                DNS_TYPE_A,
                DNS_TYPE_AAAA,
                -> {
                    if (record.addresses.isEmpty()) {
                        continue
                    }
                    val hostAddresses = addressesByHost.getOrPut(nameKey) { linkedSetOf() }
                    val before = hostAddresses.size
                    hostAddresses.addAll(record.addresses)
                    if (hostAddresses.size != before) {
                        changed = true
                    }
                }
            }
        }

        // Unsolicited answers may only include SRV/TXT/A, so keep a soft source trail.
        if (sourceIp.isNotEmpty()) {
            val directHostKey = canonicalName(sourceIp)
            displayNames.putIfAbsent(directHostKey, sourceIp)
        }

        return changed
    }

    fun snapshots(): List<Map<String, Any?>> {
        val snapshots = mutableListOf<Map<String, Any?>>()

        for (instanceKey in collectDiscoverableInstances()) {
            val serviceType = resolveServiceType(instanceKey) ?: continue
            if (!requestedTypes.contains(serviceType)) {
                continue
            }
                val srv = srvByInstance[instanceKey]
                val hostKey = srv?.target
                val hostAddresses = linkedSetOf<String>()

                if (hostKey != null) {
                    hostAddresses.addAll(addressesByHost[hostKey].orEmpty())
                }
                hostAddresses.addAll(addressesByHost[instanceKey].orEmpty())

                val displayInstance = displayNames[instanceKey] ?: instanceKey
                val typeLabel = shortServiceType(serviceType)
                val serviceName = shortInstanceName(displayInstance, serviceType)
                val hostname = hostKey?.let { displayNames[it] ?: it }
                val ttl = listOfNotNull(ttlByName[instanceKey], hostKey?.let { ttlByName[it] }).maxOrNull()

                snapshots += linkedMapOf(
                    "id" to "${typeLabel.lowercase(Locale.US)}|${serviceName.lowercase(Locale.US)}",
                    "name" to serviceName,
                    "type" to typeLabel,
                    "host" to hostname,
                    "port" to srv?.port,
                    "addresses" to hostAddresses.toList(),
                    "txtRecords" to LinkedHashMap(txtByInstance[instanceKey].orEmpty()),
                    "ttl" to ttl,
                    "lastSeenEpochMs" to (lastSeenByInstance[instanceKey] ?: System.currentTimeMillis()),
                )
        }

        return snapshots.sortedWith(
            compareBy<Map<String, Any?>>(
                { (it["type"] as? String).orEmpty() },
                { (it["name"] as? String).orEmpty() },
            ),
        )
    }

    private fun collectDiscoverableInstances(): Set<String> {
        val instances = linkedSetOf<String>()
        for (serviceType in requestedTypes) {
            instances.addAll(ptrByService[serviceType].orEmpty())
        }
        instances.addAll(srvByInstance.keys)
        instances.addAll(txtByInstance.keys)
        return instances
    }

    private fun resolveServiceType(instanceKey: String): String? {
        for ((serviceType, instances) in ptrByService) {
            if (instances.contains(instanceKey)) {
                return serviceType
            }
        }

        val firstDot = instanceKey.indexOf('.')
        if (firstDot <= 0 || firstDot >= instanceKey.lastIndex) {
            return null
        }

        val inferred = instanceKey.substring(firstDot + 1)
        return if (inferred.startsWith("_") && inferred.endsWith(".local")) {
            canonicalName(inferred)
        } else {
            null
        }
    }
}

private data class SrvRecord(
    val port: Int,
    val target: String,
)

private data class ParsedRecord(
    val name: String,
    val type: Int,
    val ttl: Int,
    val ptrTarget: String? = null,
    val srvPort: Int? = null,
    val srvTarget: String? = null,
    val txtEntries: Map<String, String> = emptyMap(),
    val addresses: List<String> = emptyList(),
)

private fun parseDnsPacket(packet: ByteArray): List<ParsedRecord> {
    if (packet.size < 12) {
        return emptyList()
    }

    val questionCount = readUInt16(packet, 4)
    val answerCount = readUInt16(packet, 6)
    val authorityCount = readUInt16(packet, 8)
    val additionalCount = readUInt16(packet, 10)
    val totalRecords = answerCount + authorityCount + additionalCount
    var offset = 12

    repeat(questionCount) {
        val (_, nextOffset) = decodeName(packet, offset)
        offset = nextOffset + 4
        if (offset > packet.size) {
            return emptyList()
        }
    }

    val records = mutableListOf<ParsedRecord>()
    repeat(totalRecords) {
        val (name, nameOffset) = decodeName(packet, offset)
        offset = nameOffset
        if (offset + 10 > packet.size) {
            return records
        }

        val type = readUInt16(packet, offset)
        val ttl = readInt32(packet, offset + 4)
        val dataLength = readUInt16(packet, offset + 8)
        val dataOffset = offset + 10
        offset = dataOffset + dataLength
        if (offset > packet.size) {
            return records
        }

        when (type) {
            DNS_TYPE_PTR -> {
                val (target, _) = decodeName(packet, dataOffset)
                records += ParsedRecord(
                    name = name,
                    type = type,
                    ttl = ttl,
                    ptrTarget = target,
                )
            }

            DNS_TYPE_SRV -> {
                if (dataLength < 7) {
                    return@repeat
                }
                val port = readUInt16(packet, dataOffset + 4)
                val (target, _) = decodeName(packet, dataOffset + 6)
                records += ParsedRecord(
                    name = name,
                    type = type,
                    ttl = ttl,
                    srvPort = port,
                    srvTarget = target,
                )
            }

            DNS_TYPE_TXT -> {
                records += ParsedRecord(
                    name = name,
                    type = type,
                    ttl = ttl,
                    txtEntries = parseTxtEntries(packet.copyOfRange(dataOffset, dataOffset + dataLength)),
                )
            }

            DNS_TYPE_A -> {
                if (dataLength == 4) {
                    val address = packet.copyOfRange(dataOffset, dataOffset + dataLength)
                    records += ParsedRecord(
                        name = name,
                        type = type,
                        ttl = ttl,
                        addresses = listOf(InetAddress.getByAddress(address).hostAddress ?: ""),
                    )
                }
            }

            DNS_TYPE_AAAA -> {
                if (dataLength == 16) {
                    val address = packet.copyOfRange(dataOffset, dataOffset + dataLength)
                    records += ParsedRecord(
                        name = name,
                        type = type,
                        ttl = ttl,
                        addresses = listOf(InetAddress.getByAddress(address).hostAddress ?: ""),
                    )
                }
            }
        }
    }

    return records
}

private fun parseTxtEntries(rdata: ByteArray): Map<String, String> {
    val out = LinkedHashMap<String, String>()
    var offset = 0

    while (offset < rdata.size) {
        val length = rdata[offset].toInt() and 0xFF
        offset += 1
        if (length == 0 || offset + length > rdata.size) {
            continue
        }

        val raw = rdata.copyOfRange(offset, offset + length)
        offset += length
        val text = String(raw, StandardCharsets.UTF_8)
        val parts = if (text.contains(";") && text.contains("=")) {
            text.split(';').filter { it.isNotEmpty() }
        } else {
            listOf(text)
        }

        for (part in parts) {
            val separator = part.indexOf('=')
            if (separator <= 0) {
                if (part.isNotEmpty()) {
                    out.putIfAbsent(part, "")
                }
                continue
            }

            val key = part.substring(0, separator)
            if (key.isEmpty()) {
                continue
            }
            out.putIfAbsent(key, part.substring(separator + 1))
        }
    }

    return out
}

private fun decodeName(packet: ByteArray, startOffset: Int): Pair<String, Int> {
    var offset = startOffset
    var jumped = false
    var nextOffset = startOffset
    var jumps = 0
    val labels = mutableListOf<String>()

    while (offset < packet.size) {
        val length = packet[offset].toInt() and 0xFF
        if (length == 0) {
            offset += 1
            if (!jumped) {
                nextOffset = offset
            }
            break
        }

        if ((length and 0xC0) == 0xC0) {
            if (offset + 1 >= packet.size) {
                break
            }
            val pointer = ((length and 0x3F) shl 8) or (packet[offset + 1].toInt() and 0xFF)
            if (!jumped) {
                nextOffset = offset + 2
            }
            offset = pointer
            jumped = true
            jumps += 1
            if (jumps > 20) {
                break
            }
            continue
        }

        offset += 1
        if (offset + length > packet.size) {
            break
        }
        labels += String(packet, offset, length, StandardCharsets.UTF_8)
        offset += length
        if (!jumped) {
            nextOffset = offset
        }
    }

    return Pair(labels.joinToString("."), nextOffset)
}

private fun buildPtrQuery(serviceType: String): ByteArray {
    val encodedName = encodeName(serviceType)
    val payload = ByteArray(12 + encodedName.size + 4)

    writeUInt16(payload, 0, Random.nextInt(0, 0x10000))
    writeUInt16(payload, 2, 0)
    writeUInt16(payload, 4, 1)
    writeUInt16(payload, 6, 0)
    writeUInt16(payload, 8, 0)
    writeUInt16(payload, 10, 0)

    System.arraycopy(encodedName, 0, payload, 12, encodedName.size)
    writeUInt16(payload, 12 + encodedName.size, DNS_TYPE_PTR)
    writeUInt16(payload, 14 + encodedName.size, 1)

    return payload
}

private fun encodeName(name: String): ByteArray {
    val labels = stripTrailingDot(name).split('.').filter { it.isNotEmpty() }
    val out = ArrayList<Byte>()

    for (label in labels) {
        val data = label.toByteArray(StandardCharsets.UTF_8)
        out += data.size.toByte()
        for (value in data) {
            out += value
        }
    }
    out += 0

    return out.toByteArray()
}

private fun normalizeServiceType(value: String): String {
    val trimmed = stripTrailingDot(value).lowercase(Locale.US)
    if (trimmed.isEmpty()) {
        return ""
    }
    return if (trimmed.endsWith(".local")) trimmed else "$trimmed.local"
}

private fun shortServiceType(value: String): String =
    stripTrailingDot(value).removeSuffix(".local")

private fun shortInstanceName(instance: String, serviceType: String): String {
    val cleanInstance = stripTrailingDot(instance)
    val cleanType = stripTrailingDot(serviceType)
    val suffix = ".$cleanType"
    return if (cleanInstance.lowercase(Locale.US).endsWith(suffix.lowercase(Locale.US))) {
        cleanInstance.dropLast(suffix.length)
    } else {
        cleanInstance
    }
}

private fun canonicalName(value: String): String =
    stripTrailingDot(value).lowercase(Locale.US)

private fun stripTrailingDot(value: String): String = value.trim().trimEnd('.')

private fun readUInt16(data: ByteArray, offset: Int): Int =
    ((data[offset].toInt() and 0xFF) shl 8) or (data[offset + 1].toInt() and 0xFF)

private fun readInt32(data: ByteArray, offset: Int): Int =
    ((data[offset].toInt() and 0xFF) shl 24) or
        ((data[offset + 1].toInt() and 0xFF) shl 16) or
        ((data[offset + 2].toInt() and 0xFF) shl 8) or
        (data[offset + 3].toInt() and 0xFF)

private fun writeUInt16(data: ByteArray, offset: Int, value: Int) {
    data[offset] = ((value ushr 8) and 0xFF).toByte()
    data[offset + 1] = (value and 0xFF).toByte()
}
