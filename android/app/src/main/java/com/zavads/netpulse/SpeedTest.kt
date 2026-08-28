package com.zavads.netpulse

import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.URL
import kotlin.math.abs
import kotlin.math.max
import kotlin.random.Random

/**
 * Cloudflare-based speed test, same methodology as the desktop apps:
 * ping (best of 8) + jitter, chunked 50 MB download (8 s from first byte),
 * chunked 16 MB upload (6 s), loaded latency during both, colo + public IP.
 */
object SpeedTest {
    @Volatile var phase = "idle" // idle | ping | download | upload | failed
    @Volatile var pingMs: Double? = null
    @Volatile var jitterMs: Double? = null
    @Volatile var downMbps: Double? = null
    @Volatile var upMbps: Double? = null
    @Volatile var loadedDownMs: Double? = null
    @Volatile var loadedUpMs: Double? = null
    @Volatile var server = ""
    @Volatile var clientIP = ""
    @Volatile var dataUsed = 0.0
    @Volatile var lastRun = 0L
    @Volatile private var cancelled = false
    @Volatile private var appCtx: android.content.Context? = null

    private const val PING_URL = "https://speed.cloudflare.com/__down?bytes=0"
    private const val DOWN_URL = "https://speed.cloudflare.com/__down?bytes=50000000"
    private const val UP_URL = "https://speed.cloudflare.com/__up"
    private const val TRACE_URL = "https://speed.cloudflare.com/cdn-cgi/trace"

    fun running() = phase == "ping" || phase == "download" || phase == "upload"

    fun cancel() { cancelled = true }

    fun start(ctx: android.content.Context? = null) {
        if (running()) return
        ctx?.let { appCtx = it.applicationContext }
        cancelled = false
        phase = "ping"
        pingMs = null; jitterMs = null; downMbps = null; upMbps = null
        loadedDownMs = null; loadedUpMs = null; server = ""; clientIP = ""; dataUsed = 0.0
        Thread { run() }.start()
    }

    private fun run() {
        try {
            trace()

            ping() // warm-up
            val pings = ArrayList<Double>()
            for (i in 0 until 8) {
                if (cancelled) { phase = "idle"; return }
                val p = ping() ?: continue
                pings.add(p)
            }
            if (pings.isNotEmpty()) {
                pingMs = pings.min()
                var j = 0.0
                for (i in 1 until pings.size) j += abs(pings[i] - pings[i - 1])
                jitterMs = if (pings.size > 1) j / (pings.size - 1) else 0.0
            }

            if (cancelled) { phase = "idle"; return }
            phase = "download"
            var loadPings = ArrayList<Double>()
            var loadStop = false
            val lp1 = Thread { loadedLoop(loadPings) { loadStop } }
            lp1.start()
            val down = measureDownload()
            loadStop = true; lp1.join(2000)
            downMbps = down
            loadedDownMs = median(loadPings)

            if (cancelled) { phase = "idle"; return }
            phase = "upload"
            loadPings = ArrayList()
            var loadStop2 = false
            val lp2 = Thread { loadedLoop(loadPings) { loadStop2 } }
            lp2.start()
            val up = measureUpload()
            loadStop2 = true; lp2.join(2000)
            upMbps = up
            loadedUpMs = median(loadPings)

            phase = if (downMbps == null && upMbps == null) "failed" else "idle"
            if (phase == "idle") {
                appCtx?.let {
                    Store.addSpeedTest(it, TestRec(System.currentTimeMillis(), Store.netLabel,
                        downMbps ?: -1.0, upMbps ?: -1.0, pingMs ?: -1.0, jitterMs ?: -1.0,
                        loadedDownMs ?: -1.0, loadedUpMs ?: -1.0, server))
                }
            }
        } catch (e: Exception) {
            phase = if (cancelled) "idle" else "failed"
        } finally {
            lastRun = System.currentTimeMillis()
        }
    }

    private fun open(url: String): HttpURLConnection {
        val c = URL(url).openConnection() as HttpURLConnection
        c.connectTimeout = 10000
        c.readTimeout = 15000
        c.useCaches = false
        return c
    }

    private fun drain(input: InputStream) {
        val buf = ByteArray(65536)
        while (input.read(buf) >= 0) { /* discard */ }
    }

    private fun ping(): Double? {
        return try {
            val t0 = System.nanoTime()
            val c = open(PING_URL)
            c.inputStream.use { drain(it) }
            c.disconnect()
            (System.nanoTime() - t0) / 1e6
        } catch (e: Exception) { null }
    }

    private fun loadedLoop(out: ArrayList<Double>, stopped: () -> Boolean) {
        while (!stopped() && !cancelled) {
            ping()?.let { synchronized(out) { out.add(it) } }
            try { Thread.sleep(400) } catch (_: InterruptedException) { return }
        }
    }

    private fun median(v: List<Double>): Double? {
        if (v.isEmpty()) return null
        val s = v.sorted()
        return if (s.size % 2 == 1) s[s.size / 2] else (s[s.size / 2 - 1] + s[s.size / 2]) / 2
    }

    private fun trace() {
        try {
            val c = open(TRACE_URL)
            val text = c.inputStream.use { it.readBytes().toString(Charsets.UTF_8) }
            c.disconnect()
            for (line in text.split("\n")) {
                if (line.startsWith("colo=")) server = line.substring(5) + " · Cloudflare"
                if (line.startsWith("ip=")) clientIP = line.substring(3)
            }
        } catch (_: Exception) {}
    }

    private fun measureDownload(): Double? {
        var bytes = 0L
        var started = 0L
        val capMs = 8000L
        val buf = ByteArray(131072)
        val hardDeadline = System.currentTimeMillis() + 30000

        while (System.currentTimeMillis() < hardDeadline && !cancelled) {
            if (started > 0 && System.currentTimeMillis() - started >= capMs) break
            val reqStart = System.currentTimeMillis()
            var reqBytes = 0L
            try {
                val c = open(DOWN_URL)
                c.inputStream.use { input ->
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        if (started == 0L) started = System.currentTimeMillis()
                        bytes += n; reqBytes += n
                        pushLive(true, bytes, started)
                        if (System.currentTimeMillis() - started >= capMs) break
                    }
                }
                c.disconnect()
            } catch (e: Exception) { break }
            if (reqBytes < 10_000 && System.currentTimeMillis() - reqStart < 500) break
        }
        if (started == 0L) return null
        val elapsed = (System.currentTimeMillis() - started) / 1000.0
        dataUsed += bytes
        if (elapsed < 1 || bytes < 30_000) return null
        return bytes * 8 / elapsed / 1e6
    }

    private fun measureUpload(): Double? {
        val chunk = ByteArray(8 * 1024 * 1024)
        Random.nextBytes(chunk)
        var bytes = 0L
        var started = 0L
        val capMs = 6000L
        val hardDeadline = System.currentTimeMillis() + 25000

        while (System.currentTimeMillis() < hardDeadline && !cancelled) {
            if (started > 0 && System.currentTimeMillis() - started >= capMs) break
            val reqStart = System.currentTimeMillis()
            val before = bytes
            try {
                val c = open(UP_URL)
                c.doOutput = true
                c.requestMethod = "POST"
                c.setChunkedStreamingMode(65536)
                val out: OutputStream = c.outputStream
                var off = 0
                while (off < chunk.size) {
                    val n = minOf(65536, chunk.size - off)
                    out.write(chunk, off, n)
                    out.flush()
                    if (started == 0L) started = System.currentTimeMillis()
                    off += n; bytes += n
                    pushLive(false, bytes, started)
                    if (System.currentTimeMillis() - started >= capMs || cancelled) break
                }
                out.close()
                try { c.inputStream.use { drain(it) } } catch (_: Exception) {}
                c.disconnect()
            } catch (e: Exception) {
                if (started == 0L) break
            }
            if (bytes - before < 10_000 && System.currentTimeMillis() - reqStart < 500) break
        }
        if (started == 0L) return null
        val elapsed = (System.currentTimeMillis() - started) / 1000.0
        dataUsed += bytes
        if (elapsed < 1 || bytes < 30_000) return null
        return bytes * 8 / elapsed / 1e6
    }

    private var lastLive = 0L
    private fun pushLive(down: Boolean, bytes: Long, started: Long) {
        val now = System.currentTimeMillis()
        if (now - lastLive < 250) return
        lastLive = now
        val elapsed = max((now - started) / 1000.0, 0.05)
        val mbps = bytes * 8 / elapsed / 1e6
        if (down) downMbps = mbps else upMbps = mbps
    }
}
