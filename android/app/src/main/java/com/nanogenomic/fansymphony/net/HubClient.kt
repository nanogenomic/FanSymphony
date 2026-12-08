package com.nanogenomic.fansymphony.net

import org.json.JSONArray
import org.json.JSONObject
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL

/**
 * Thin client for the `fansymphony serve` REST hub (see scripts/fansymphony_ingest.py).
 *
 * Default base URL targets the loopback hub; users may point it at any
 * reachable host from the Devices tab. No private hostnames/IPs/usernames are
 * baked in — everything is configurable at runtime.
 */
class HubClient(@Volatile var baseUrl: String = DEFAULT_BASE_URL) {

    companion object {
        const val DEFAULT_BASE_URL = "http://127.0.0.1:19110"
        private const val CONNECT_TIMEOUT_MS = 4000
        private const val READ_TIMEOUT_MS = 8000
    }

    fun health(): JSONObject = getJson("/health")

    fun devices(): JSONArray {
        val obj = getJson("/api/devices")
        return when {
            obj.isNull("devices") -> JSONArray()
            obj.optJSONArray("devices") != null -> obj.getJSONArray("devices")
            else -> JSONArray(obj.getString("devices"))
        }
    }

    fun discover(): JSONObject = postJson("/api/discover", JSONObject())

    fun probe(body: JSONObject): JSONObject = postJson("/api/probe", body)

    fun setRole(deviceId: String, role: String): JSONObject {
        val body = JSONObject().put("device", deviceId).put("role", role)
        return postJson("/api/devices/role", body)
    }

    fun calibrate(body: JSONObject): JSONObject = postJson("/api/calibrate", body)

    /** Stream raw PCM16 mono 48 kHz to the hub for server-side analysis. */
    fun postPcm(pcm16Mono48k: ByteArray): Int {
        val conn = openConnection("/pcm")
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setFixedLengthStreamingMode(pcm16Mono48k.size)
        conn.setRequestProperty("Content-Type", "application/octet-stream")
        conn.connect()
        conn.outputStream.use { it.write(pcm16Mono48k) }
        return conn.responseCode
    }

    private fun getJson(path: String): JSONObject {
        val conn = openConnection(path)
        conn.requestMethod = "GET"
        conn.connect()
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val text = stream?.bufferedReader()?.use { it.readText() } ?: "{}"
        conn.disconnect()
        if (code !in 200..299) throw HubException("GET $path failed: HTTP $code")
        return JSONObject(text)
    }

    private fun postJson(path: String, body: JSONObject): JSONObject {
        val conn = openConnection(path)
        conn.requestMethod = "POST"
        conn.doOutput = true
        conn.setRequestProperty("Content-Type", "application/json")
        val payload = body.toString().toByteArray()
        conn.setFixedLengthStreamingMode(payload.size)
        conn.connect()
        val os: OutputStream = conn.outputStream
        os.write(payload)
        os.flush()
        val code = conn.responseCode
        val stream = if (code in 200..299) conn.inputStream else conn.errorStream
        val text = stream?.bufferedReader()?.use { it.readText() } ?: "{}"
        conn.disconnect()
        if (code !in 200..299) throw HubException("POST $path failed: HTTP $code — $text")
        return JSONObject(text)
    }

    private fun openConnection(path: String): HttpURLConnection {
        val base = baseUrl.trimEnd('/')
        val url = URL(base + path)
        val conn = url.openConnection() as HttpURLConnection
        conn.connectTimeout = CONNECT_TIMEOUT_MS
        conn.readTimeout = READ_TIMEOUT_MS
        conn.requestMethod = "GET"
        return conn
    }

    class HubException(message: String) : Exception(message)
}