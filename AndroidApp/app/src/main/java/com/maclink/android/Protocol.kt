package com.maclink.android

import org.json.JSONObject
import java.io.DataInputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

object PacketType {
    const val HELLO: Byte = 0x01
    const val HELLO_ACK: Byte = 0x02
    const val PING: Byte = 0x03
    const val PONG: Byte = 0x04

    const val NOTIFICATION_POST: Byte = 0x10
    const val NOTIFICATION_REMOVE: Byte = 0x11
    const val NOTIFICATION_REPLY: Byte = 0x12
    const val NOTIFICATION_DISMISS: Byte = 0x13
    const val NOTIFICATION_ACTION: Byte = 0x14

    const val CLIPBOARD_SYNC: Byte = 0x20

    const val FILE_OFFER: Byte = 0x30
    const val FILE_CHUNK: Byte = 0x31
    const val FILE_COMPLETE: Byte = 0x32

    const val SCREEN_CONTROL_CMD: Byte = 0x40
    const val INPUT_TOUCH: Byte = 0x41
    const val INPUT_NAV: Byte = 0x42
    const val INPUT_TEXT: Byte = 0x43

    const val SCREEN_FRAME: Byte = 0x50
    const val LOCK_MAC: Byte = 0x60
    const val TETHER_CONTROL: Byte = 0x61
}

data class Packet(val type: Byte, val payload: ByteArray)

object PacketCodec {
    fun writePacket(out: OutputStream, type: Byte, payload: ByteArray) {
        val header = ByteBuffer.allocate(5).order(ByteOrder.BIG_ENDIAN)
        header.put(type)
        header.putInt(payload.size)
        synchronized(out) {
            out.write(header.array())
            if (payload.isNotEmpty()) {
                out.write(payload)
            }
            out.flush()
        }
    }

    fun writeJson(out: OutputStream, type: Byte, json: JSONObject) {
        writePacket(out, type, json.toString().toByteArray(Charsets.UTF_8))
    }

    fun writeFileChunk(out: OutputStream, transferId: String, chunk: ByteArray, length: Int) {
        val idBytes = transferId.toByteArray(Charsets.UTF_8)
        val payload = ByteBuffer.allocate(4 + idBytes.size + length).order(ByteOrder.BIG_ENDIAN)
        payload.putInt(idBytes.size)
        payload.put(idBytes)
        payload.put(chunk, 0, length)
        writePacket(out, PacketType.FILE_CHUNK, payload.array())
    }

    fun writeScreenFrame(out: OutputStream, width: Int, height: Int, jpegBytes: ByteArray) {
        val payload = ByteBuffer.allocate(8 + jpegBytes.size).order(ByteOrder.BIG_ENDIAN)
        payload.putInt(width)
        payload.putInt(height)
        payload.put(jpegBytes)
        writePacket(out, PacketType.SCREEN_FRAME, payload.array())
    }

    fun readPacket(input: DataInputStream): Packet {
        val type = input.readByte()
        val length = input.readInt()
        if (length < 0 || length > 32 * 1024 * 1024) {
            throw IllegalStateException("Invalid packet length: $length")
        }
        val payload = ByteArray(length)
        if (length > 0) {
            input.readFully(payload)
        }
        return Packet(type, payload)
    }
}
