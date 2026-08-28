package com.zavads.netpulse

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Button
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : AppCompatActivity() {

    private val handler = Handler(Looper.getMainLooper())
    private lateinit var chart: ChartView

    private val refresher = object : Runnable {
        override fun run() {
            refresh()
            handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(R.layout.activity_main)
        chart = findViewById(R.id.chart)

        requestPermissions()
        MonitorService.start(this)

        val tabs = mapOf(
            R.id.tab5m to "m5",
            R.id.tab1h to "h1",
            R.id.tab24h to "h24",
        )
        for ((id, r) in tabs) {
            findViewById<Button>(id).setOnClickListener {
                chart.range = r
                updateTabHighlight(tabs, id)
                chart.invalidate()
            }
        }
        updateTabHighlight(tabs, R.id.tab5m)

        findViewById<Button>(R.id.stBtn).setOnClickListener {
            if (SpeedTest.running()) SpeedTest.cancel() else SpeedTest.start(applicationContext)
        }
    }

    private fun updateTabHighlight(tabs: Map<Int, String>, activeId: Int) {
        for ((id, _) in tabs) {
            val b = findViewById<Button>(id)
            b.setTextColor(
                ContextCompat.getColor(this, if (id == activeId) R.color.down else R.color.text)
            )
        }
    }

    private fun requestPermissions() {
        val wanted = ArrayList<String>()
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) wanted.add(Manifest.permission.POST_NOTIFICATIONS)
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED)
            wanted.add(Manifest.permission.ACCESS_FINE_LOCATION)
        if (wanted.isNotEmpty()) ActivityCompat.requestPermissions(this, wanted.toTypedArray(), 1)
    }

    override fun onResume() {
        super.onResume()
        handler.post(refresher)
    }

    override fun onPause() {
        super.onPause()
        handler.removeCallbacks(refresher)
    }

    private fun tv(id: Int): TextView = findViewById(id)

    private fun fmtMbps(v: Double?): String =
        if (v == null) "—" else (if (v >= 100) "%.0f".format(v) else "%.1f".format(v)) + " Mbps"

    private fun fmtMs(v: Double?): String = if (v == null) "—" else "%.0f ms".format(v)

    private fun refresh() {
        tv(R.id.downSpeed).text = Store.fmtSpeed(Store.downSpeed)
        tv(R.id.upSpeed).text = Store.fmtSpeed(Store.upSpeed)
        tv(R.id.netName).text = Store.netName
        tv(R.id.netKind).text = when (Store.netKind) {
            "wifi" -> "Wi-Fi"; "mobile" -> "Mobile data"; "lan" -> "Ethernet"
            "offline" -> "Offline"; else -> "Network"
        }
        tv(R.id.netAddr).text = if (Store.localIP.isNotEmpty()) "IP ${Store.localIP}" else ""

        fun setTile(total: Int, sub: Int, v: DoubleArray) {
            tv(total).text = Store.fmtBytes(v[0] + v[1])
            tv(sub).text = "↓ ${Store.fmtBytes(v[0])}   ↑ ${Store.fmtBytes(v[1])}"
        }
        setTile(R.id.t5m, R.id.s5m, Store.usage(300_000))
        setTile(R.id.t1h, R.id.s1h, Store.usage(3600_000))
        setTile(R.id.t24h, R.id.s24h, Store.usage(86_400_000))
        setTile(R.id.tToday, R.id.sToday, Store.usageToday())

        val btn = findViewById<Button>(R.id.stBtn)
        btn.text = if (SpeedTest.running()) "Stop" else "Run"
        val main = tv(R.id.stMain)
        val detail = tv(R.id.stDetail)
        when (SpeedTest.phase) {
            "ping" -> { main.text = "Measuring latency & jitter…"; detail.text = "" }
            "download" -> { main.text = "Download: ${fmtMbps(SpeedTest.downMbps)}"; detail.text = "" }
            "upload" -> { main.text = "Upload: ${fmtMbps(SpeedTest.upMbps)}"; detail.text = "" }
            "failed" -> { main.text = "Speed test failed — try again"; detail.text = "" }
            else -> {
                if (SpeedTest.lastRun > 0) {
                    main.text = "↓ ${fmtMbps(SpeedTest.downMbps)}   ↑ ${fmtMbps(SpeedTest.upMbps)}"
                    val meta = listOf(
                        if (SpeedTest.server.isNotEmpty()) "Server ${SpeedTest.server}" else "",
                        if (SpeedTest.clientIP.isNotEmpty()) "IP ${SpeedTest.clientIP}" else "",
                        if (SpeedTest.dataUsed > 0) "used ${Store.fmtBytes(SpeedTest.dataUsed)}" else "",
                    ).filter { it.isNotEmpty() }.joinToString(" · ")
                    detail.text = "Ping ${fmtMs(SpeedTest.pingMs)} · Jitter ${fmtMs(SpeedTest.jitterMs)}\n" +
                        "Loaded: ↓ ${fmtMs(SpeedTest.loadedDownMs)} ↑ ${fmtMs(SpeedTest.loadedUpMs)}\n" + meta
                } else {
                    main.text = "Speed test"
                    detail.text = "Measures real link speed (uses ~100 MB)"
                }
            }
        }

        refreshTestHistory()

        val since = SimpleDateFormat("d MMM", Locale.getDefault()).format(Date(Store.trackingSince))
        tv(R.id.footer).text = "Stats since $since · collected while NetPulse is running"

        chart.invalidate()
    }

    private var lastHistCount = -1

    private fun refreshTestHistory() {
        val recs = synchronized(Store) { Store.speedTests.toList() }
        val card = findViewById<android.view.View>(R.id.stHistoryCard)
        if (recs.isEmpty()) {
            card.visibility = android.view.View.GONE
            lastHistCount = 0
            return
        }
        card.visibility = android.view.View.VISIBLE
        if (recs.size == lastHistCount) return   // rebuild only when a new test lands
        lastHistCount = recs.size
        val df = SimpleDateFormat("d MMM HH:mm", Locale.getDefault())
        fun m(v: Double) = if (v < 0) "—" else if (v >= 100) "%.0f".format(v) else "%.1f".format(v)
        tv(R.id.stHistory).text = recs.takeLast(10).reversed().joinToString("\n") { r ->
            val net = if (r.net.isEmpty()) "" else "  ·  ${r.net}"
            val ping = if (r.ping < 0) "" else "  ·  ping %.0f ms".format(r.ping)
            "${df.format(Date(r.t))}   ↓ ${m(r.down)}  ↑ ${m(r.up)} Mbps$ping$net"
        }
    }
}
