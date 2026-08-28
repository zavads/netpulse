package com.zavads.netpulse

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

data class Sample(val t: Long, val rx: Double, val tx: Double, val dur: Double)
data class Bucket(val t: Long, var rx: Double, var tx: Double, val network: String = "")
/** One completed speed test; negative values mean "not measured". */
data class TestRec(val t: Long, val net: String, val down: Double, val up: Double,
                   val ping: Double, val jitter: Double, val ldown: Double, val lup: Double,
                   val server: String)

/**
 * Shared in-memory store + persistence, mirroring the desktop apps:
 * per-second samples (1 h), per-minute buckets (24 h),
 * per-hour buckets with network label (400 days).
 */
object Store {
    var downSpeed = 0.0
    var upSpeed = 0.0
    var netKind = "offline"
    var netName = "No connection"
    var netLabel = "Unknown"
    var localIP = ""
    var trackingSince = System.currentTimeMillis()

    val seconds = ArrayList<Sample>()
    val minutes = ArrayList<Bucket>()
    val hours = ArrayList<Bucket>()
    val speedTests = ArrayList<TestRec>()

    var curMinStart = minuteStart(System.currentTimeMillis())
    var curMinRx = 0.0
    var curMinTx = 0.0
    var curHourStart = hourStart(System.currentTimeMillis())
    val curHourNets = HashMap<String, DoubleArray>() // [rx, tx]

    private const val MAX_AGE_MS = 400L * 24 * 3600 * 1000

    fun minuteStart(t: Long) = t / 60000L * 60000L
    fun hourStart(t: Long) = t / 3600000L * 3600000L

    @Synchronized
    fun addTick(now: Long, dRx: Double, dTx: Double, elapsedSec: Double) {
        advance(now)
        if (elapsedSec > 5) { // gap after doze/sleep: drop
            downSpeed = 0.0; upSpeed = 0.0
            return
        }
        downSpeed = dRx / elapsedSec
        upSpeed = dTx / elapsedSec
        seconds.add(Sample(now, dRx, dTx, elapsedSec))
        val hourAgo = now - 3600_000
        while (seconds.isNotEmpty() && seconds[0].t < hourAgo) seconds.removeAt(0)

        curMinRx += dRx
        curMinTx += dTx
        if (dRx > 0 || dTx > 0) {
            val v = curHourNets.getOrPut(netLabel) { doubleArrayOf(0.0, 0.0) }
            v[0] += dRx
            v[1] += dTx
        }
    }

    private fun advance(now: Long) {
        val m = minuteStart(now)
        if (m != curMinStart) {
            if (curMinRx > 0 || curMinTx > 0) minutes.add(Bucket(curMinStart, curMinRx, curMinTx))
            val dayAgo = now - 86400_000
            while (minutes.isNotEmpty() && minutes[0].t < dayAgo) minutes.removeAt(0)
            curMinStart = m; curMinRx = 0.0; curMinTx = 0.0
        }
        val h = hourStart(now)
        if (h != curHourStart) {
            for ((net, v) in curHourNets) if (v[0] > 0 || v[1] > 0) hours.add(Bucket(curHourStart, v[0], v[1], net))
            curHourNets.clear()
            curHourStart = h
            hours.sortBy { it.t }
            val ageCut = now - MAX_AGE_MS
            while (hours.isNotEmpty() && hours[0].t < ageCut) hours.removeAt(0)
        }
    }

    @Synchronized
    fun usage(windowMs: Long): DoubleArray {
        val cut = System.currentTimeMillis() - windowMs
        var rx = 0.0; var tx = 0.0
        if (windowMs <= 3600_000) {
            for (s in seconds) if (s.t >= cut) { rx += s.rx; tx += s.tx }
        } else {
            rx = curMinRx; tx = curMinTx
            for (b in minutes) if (b.t >= cut) { rx += b.rx; tx += b.tx }
        }
        return doubleArrayOf(rx, tx)
    }

    @Synchronized
    fun usageToday(): DoubleArray {
        val cal = java.util.Calendar.getInstance()
        cal.set(java.util.Calendar.HOUR_OF_DAY, 0); cal.set(java.util.Calendar.MINUTE, 0)
        cal.set(java.util.Calendar.SECOND, 0); cal.set(java.util.Calendar.MILLISECOND, 0)
        val start = cal.timeInMillis
        var rx = curMinRx; var tx = curMinTx
        for (b in minutes) if (b.t >= start) { rx += b.rx; tx += b.tx }
        return doubleArrayOf(rx, tx)
    }

    // ---- speed test history ----

    @Synchronized
    fun addSpeedTest(ctx: Context, r: TestRec) {
        speedTests.add(r)
        while (speedTests.size > 500) speedTests.removeAt(0)
        try {
            val arr = JSONArray()
            for (t in speedTests) {
                arr.put(JSONObject().put("t", t.t).put("net", t.net)
                    .put("d", t.down).put("u", t.up).put("p", t.ping).put("j", t.jitter)
                    .put("ld", t.ldown).put("lu", t.lup).put("s", t.server))
            }
            File(ctx.filesDir, "speedtests.json").writeText(arr.toString())
        } catch (_: Exception) {}
    }

    private fun loadSpeedTests(ctx: Context) {
        try {
            val f = File(ctx.filesDir, "speedtests.json")
            if (!f.exists()) return
            val arr = JSONArray(f.readText())
            speedTests.clear()
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                speedTests.add(TestRec(o.getLong("t"), o.optString("net", ""),
                    o.optDouble("d", -1.0), o.optDouble("u", -1.0),
                    o.optDouble("p", -1.0), o.optDouble("j", -1.0),
                    o.optDouble("ld", -1.0), o.optDouble("lu", -1.0),
                    o.optString("s", "")))
            }
        } catch (_: Exception) {}
    }

    // ---- persistence ----

    private fun bucketsToJson(list: List<Bucket>): JSONArray {
        val arr = JSONArray()
        for (b in list) {
            val o = JSONObject()
            o.put("t", b.t); o.put("rx", b.rx); o.put("tx", b.tx)
            if (b.network.isNotEmpty()) o.put("n", b.network)
            arr.put(o)
        }
        return arr
    }

    private fun bucketsFromJson(arr: JSONArray): ArrayList<Bucket> {
        val out = ArrayList<Bucket>()
        for (i in 0 until arr.length()) {
            val o = arr.getJSONObject(i)
            out.add(Bucket(o.getLong("t"), o.getDouble("rx"), o.getDouble("tx"), o.optString("n", "")))
        }
        return out
    }

    @Synchronized
    fun save(ctx: Context) {
        try {
            val hoursObj = JSONObject()
            hoursObj.put("since", trackingSince)
            hoursObj.put("hours", bucketsToJson(hours))
            File(ctx.filesDir, "hours.json").writeText(hoursObj.toString())

            val rec = JSONObject()
            rec.put("minutes", bucketsToJson(minutes))
            if (curMinRx > 0 || curMinTx > 0) {
                rec.put("curMinute", JSONObject().put("t", curMinStart).put("rx", curMinRx).put("tx", curMinTx))
            }
            val ch = JSONArray()
            for ((net, v) in curHourNets) {
                ch.put(JSONObject().put("t", curHourStart).put("rx", v[0]).put("tx", v[1]).put("n", net))
            }
            rec.put("curHour", ch)
            File(ctx.filesDir, "recent.json").writeText(rec.toString())
        } catch (_: Exception) {}
    }

    @Synchronized
    fun load(ctx: Context) {
        loadSpeedTests(ctx)
        try {
            val hf = File(ctx.filesDir, "hours.json")
            if (hf.exists()) {
                val o = JSONObject(hf.readText())
                trackingSince = o.optLong("since", System.currentTimeMillis())
                hours.clear(); hours.addAll(bucketsFromJson(o.getJSONArray("hours")))
            }
            val rf = File(ctx.filesDir, "recent.json")
            if (rf.exists()) {
                val o = JSONObject(rf.readText())
                val dayAgo = System.currentTimeMillis() - 86400_000
                minutes.clear()
                for (b in bucketsFromJson(o.getJSONArray("minutes"))) if (b.t >= dayAgo) minutes.add(b)
                o.optJSONObject("curMinute")?.let {
                    val t = it.getLong("t")
                    if (t == curMinStart) { curMinRx = it.getDouble("rx"); curMinTx = it.getDouble("tx") }
                    else if (t >= dayAgo) minutes.add(Bucket(t, it.getDouble("rx"), it.getDouble("tx")))
                }
                val ch = o.optJSONArray("curHour")
                if (ch != null) for (b in bucketsFromJson(ch)) {
                    if (b.t == curHourStart) {
                        val v = curHourNets.getOrPut(b.network) { doubleArrayOf(0.0, 0.0) }
                        v[0] += b.rx; v[1] += b.tx
                    } else hours.add(b)
                }
                hours.sortBy { it.t }
            }
        } catch (_: Exception) {}
    }

    fun fmtBytes(b: Double): String {
        return when {
            b < 1023.5 -> "%.0f B".format(b)
            b < 1023.5 * 1024 -> "%.0f KB".format(b / 1024)
            b < 1023.5 * 1048576 -> { val m = b / 1048576; if (m < 9.95) "%.1f MB".format(m) else "%.0f MB".format(m) }
            else -> { val g = b / 1073741824; if (g < 9.995) "%.2f GB".format(g) else "%.1f GB".format(g) }
        }
    }

    fun fmtSpeed(b: Double) = fmtBytes(b) + "/s"
}
