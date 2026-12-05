package dev.superair.head

import android.content.Context
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.hardware.usb.UsbRequest
import android.os.Process
import android.os.SystemClock
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.zip.CRC32

/**
 * The glasses' own IMU, read straight off USB.
 *
 * Xreal glasses are not an Android sensor: the IMU is a vendor HID interface on the same USB-C
 * cable as the picture. It streams a 64-byte report a millisecond once asked to, and asking is one
 * framed command. The framing and the report layout are those of ar-drivers-rs and
 * nrealAirLinuxDriver (both MIT), the two open drivers that worked them out.
 *
 * Android's HID driver may already hold the interface; claiming it with force takes it over, and
 * nothing else on the phone uses it. Opening the device needs a USB permission, which the shell
 * host grants without the dialog, because the dialog would come up on the cover.
 */
class XrealImu(
    private val context: Context,
    /** Called on the reading thread with each sample: nanos (elapsedRealtimeNanos base), gyro in rad/s, accel in g. */
    private val sink: (now: Long, gx: Float, gy: Float, gz: Float, ax: Float, ay: Float, az: Float) -> Unit,
) {
    @Volatile private var running = false
    private var thread: Thread? = null

    /** Whether samples are arriving right now. */
    @Volatile var streaming = false
        private set

    fun start() {
        if (running) return
        running = true
        thread = Thread(::loop, "SuperAir IMU").also { it.start() }
    }

    fun stop() {
        running = false
        thread?.interrupt()
        thread = null
    }

    private fun loop() {
        Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_DISPLAY)
        var asked = 0L
        while (running) {
            val device = find()
            if (device == null) { pause(1000); continue }
            val usb = context.getSystemService(UsbManager::class.java)
            if (!usb.hasPermission(device)) {
                // Ask the host at most every few seconds; it may not be up yet.
                if (SystemClock.elapsedRealtime() - asked > 3000) {
                    asked = SystemClock.elapsedRealtime()
                    val host = dev.superair.Air.host
                    if (host != null) runCatching { host.grantUsb(android.os.Bundle().apply { putParcelable("device", device) }) }
                        .onFailure { Log.w(TAG, "grantUsb failed", it) }
                }
                pause(300)
                continue
            }
            runCatching { stream(usb, device) }.onFailure { if (running) Log.w(TAG, "IMU stream ended", it) }
            streaming = false
            pause(500)
        }
    }

    private fun pause(ms: Long) = try { Thread.sleep(ms) } catch (_: InterruptedException) { }

    private fun find(): UsbDevice? {
        val usb = context.getSystemService(UsbManager::class.java) ?: return null
        return usb.deviceList.values.firstOrNull { it.vendorId == VENDOR }
    }

    private fun stream(usb: UsbManager, device: UsbDevice) {
        // Air 2 Ultra puts the IMU on interface 2 with 512-byte reports; every other model on 3.
        val number = if (device.productId == PID_AIR_2_ULTRA) 2 else 3
        val intf: UsbInterface = (0 until device.interfaceCount).map(device::getInterface)
            .firstOrNull { it.id == number && it.interfaceClass == UsbConstants.USB_CLASS_HID }
            ?: error("no IMU interface on ${device.productName} ${"%04x".format(device.productId)}")
        var input: UsbEndpoint? = null
        var output: UsbEndpoint? = null
        for (i in 0 until intf.endpointCount) {
            val e = intf.getEndpoint(i)
            if (e.direction == UsbConstants.USB_DIR_IN) input = e else output = e
        }
        input ?: error("IMU interface has no IN endpoint")
        val connection: UsbDeviceConnection = usb.openDevice(device) ?: error("openDevice failed")
        val requests = ArrayList<UsbRequest>()
        try {
            check(connection.claimInterface(intf, true)) { "claimInterface failed" }
            val size = input.maxPacketSize.coerceAtLeast(64)
            fun command(id: Int, data: ByteArray) {
                val packet = frame(id, data, size)
                if (output != null) connection.bulkTransfer(output, packet, packet.size, 250)
                else connection.controlTransfer(0x21, 0x09, 0x0200, intf.id, packet, packet.size, 250) // SET_REPORT
            }
            command(CMD_STREAM, byteArrayOf(1))
            Log.i(TAG, "IMU on ${device.productName} ${"%04x".format(device.productId)}, interface ${intf.id}")

            // Several reads in flight, so a late wake-up of this thread never costs a report.
            repeat(8) {
                val r = UsbRequest()
                check(r.initialize(connection, input))
                val buffer = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN)
                r.clientData = buffer
                check(r.queue(buffer))
                requests += r
            }
            var lastData = SystemClock.elapsedRealtime()
            var lastAsk = lastData
            while (running) {
                val done = try { connection.requestWait(250) } catch (_: java.util.concurrent.TimeoutException) { null }
                val now = SystemClock.elapsedRealtimeNanos()
                if (done == null) {
                    // A stream that stopped is asked again; one that stays silent is reopened.
                    val idle = SystemClock.elapsedRealtime() - lastData
                    if (idle > 3000) error("IMU silent for ${idle}ms")
                    if (SystemClock.elapsedRealtime() - lastAsk > 1000) { lastAsk = SystemClock.elapsedRealtime(); command(CMD_STREAM, byteArrayOf(1)) }
                    streaming = false
                    continue
                }
                val buffer = done.clientData as ByteBuffer
                if (buffer.position() >= 54 && buffer.get(0) == 0x01.toByte() && buffer.get(1) == 0x02.toByte()) {
                    lastData = SystemClock.elapsedRealtime()
                    streaming = true
                    parse(buffer, now)
                }
                buffer.clear()
                if (!done.queue(buffer)) error("requeue failed")
            }
        } finally {
            streaming = false
            runCatching { connection.releaseInterface(intf) }
            requests.forEach { runCatching { it.cancel(); it.close() } }
            connection.close()
        }
    }

    private fun parse(b: ByteBuffer, now: Long) {
        val gMul = (b.getShort(12).toInt() and 0xFFFF).toFloat()
        val gDiv = b.getInt(14).toFloat()
        val aMul = (b.getShort(27).toInt() and 0xFFFF).toFloat()
        val aDiv = b.getInt(29).toFloat()
        if (gDiv == 0f || aDiv == 0f) return
        val g = gMul / gDiv * DEG
        val a = aMul / aDiv
        // Raw axes to the head's: X right, Y up, Z back towards the wearer (ar-drivers-rs's mapping).
        val rgx = i24(b, 18) * g; val rgy = i24(b, 21) * g; val rgz = i24(b, 24) * g
        val rax = i24(b, 33) * a; val ray = i24(b, 36) * a; val raz = i24(b, 39) * a
        sink(now, -rgx, rgz, rgy, -rax, raz, ray)
    }

    private fun i24(b: ByteBuffer, at: Int): Float {
        val v = (b.get(at).toInt() and 0xFF) or ((b.get(at + 1).toInt() and 0xFF) shl 8) or (b.get(at + 2).toInt() shl 16)
        return v.toFloat()
    }

    /** 0xAA, CRC-32 of what follows it, the length (id, two spare bytes, data), the id, the data. */
    private fun frame(id: Int, data: ByteArray, size: Int): ByteArray {
        val out = ByteArray(size)
        val length = data.size + 3
        out[0] = 0xAA.toByte()
        out[5] = (length and 0xFF).toByte(); out[6] = (length shr 8).toByte()
        out[7] = id.toByte()
        data.copyInto(out, 8)
        val crc = CRC32().apply { update(out, 5, length) }.value
        for (i in 0 until 4) out[1 + i] = (crc shr (8 * i)).toByte()
        return out
    }

    companion object {
        private const val TAG = "SuperAirHead"
        const val VENDOR = 0x3318
        const val PID_AIR_2_ULTRA = 0x0426
        private const val CMD_STREAM = 0x19
        private const val DEG = (Math.PI / 180.0).toFloat()
    }
}
