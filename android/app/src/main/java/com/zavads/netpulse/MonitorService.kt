package com.zavads.netpulse

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.TrafficStats
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) {
            MonitorService.start(context)
        }
    }
}

class MonitorService : Service() {

    companion object {
        const val CHANNEL_ID = "netpulse_live"
        const val NOTIF_ID = 1

        fun start(ctx: Context) {
            val i = Intent(ctx, MonitorService::class.java)
            if (Build.VERSION.SDK_INT >= 26) ctx.startForegroundService(i) else ctx.startService(i)
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private var lastRx = -1L
    private var lastTx = -1L
    private var lastTick = 0L
    private var ticksSinceSave = 0
    private var ticksSinceNet = 0

    private val ticker = object : Runnable {
        override fun run() {
            tick()
            handler.postDelayed(this, 1000)
        }
    }

    override fun onCreate() {
        super.onCreate()
        Store.load(this)
        createChannel()
        startForeground(NOTIF_ID, buildNotification("Starting…"))
        lastRx = totalRx(); lastTx = totalTx(); lastTick = System.currentTimeMillis()
        updateNetInfo()
        handler.post(ticker)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_STICKY

    override fun onDestroy() {
        handler.removeCallbacks(ticker)
        Store.save(this)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun totalRx(): Long {
        val v = TrafficStats.getTotalRxBytes()
        return if (v == TrafficStats.UNSUPPORTED.toLong()) 0 else v
    }

    private fun totalTx(): Long {
        val v = TrafficStats.getTotalTxBytes()
        return if (v == TrafficStats.UNSUPPORTED.toLong()) 0 else v
    }

    private fun tick() {
        val now = System.currentTimeMillis()
        val rx = totalRx(); val tx = totalTx()
        val elapsed = (now - lastTick) / 1000.0
        if (lastRx >= 0 && elapsed > 0.05) {
            val dRx = if (rx >= lastRx) (rx - lastRx).toDouble() else 0.0
            val dTx = if (tx >= lastTx) (tx - lastTx).toDouble() else 0.0
            Store.addTick(now, dRx, dTx, elapsed)
        }
        lastRx = rx; lastTx = tx; lastTick = now

        ticksSinceNet++
        if (ticksSinceNet >= 5) { ticksSinceNet = 0; updateNetInfo() }

        ticksSinceSave++
        if (ticksSinceSave >= 60) {
            ticksSinceSave = 0
            Thread { Store.save(this) }.start()
        }

        val text = "↓ ${Store.fmtSpeed(Store.downSpeed)}   ↑ ${Store.fmtSpeed(Store.upSpeed)}"
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIF_ID, buildNotification(text))
    }

    @Suppress("DEPRECATION")
    private fun updateNetInfo() {
        try {
            val cm = getSystemService(CONNECTIVITY_SERVICE) as ConnectivityManager
            val caps = cm.getNetworkCapabilities(cm.activeNetwork)
            if (caps == null) {
                Store.netKind = "offline"; Store.netName = "No connection"; Store.netLabel = "Unknown"
                return
            }
            when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> {
                    Store.netKind = "wifi"
                    var ssid = ""
                    try {
                        val wm = applicationContext.getSystemService(WIFI_SERVICE) as WifiManager
                        ssid = wm.connectionInfo?.ssid?.trim('"') ?: ""
                        if (ssid == "<unknown ssid>") ssid = ""
                    } catch (_: Exception) {}
                    Store.netName = if (ssid.isNotEmpty()) ssid else "Wi-Fi"
                    Store.netLabel = if (ssid.isNotEmpty()) "Wi-Fi · $ssid" else "Wi-Fi"
                }
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> {
                    Store.netKind = "mobile"; Store.netName = "Mobile data"; Store.netLabel = "Cellular"
                }
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> {
                    Store.netKind = "lan"; Store.netName = "Ethernet"; Store.netLabel = "LAN"
                }
                else -> {
                    Store.netKind = "other"; Store.netName = "Network"; Store.netLabel = "Network"
                }
            }
            Store.localIP = localIP()
        } catch (_: Exception) {}
    }

    private fun localIP(): String {
        try {
            val ifaces = java.net.NetworkInterface.getNetworkInterfaces()
            for (ifc in ifaces) {
                if (!ifc.isUp || ifc.isLoopback) continue
                for (addr in ifc.inetAddresses) {
                    if (addr is java.net.Inet4Address && !addr.isLoopbackAddress) {
                        return addr.hostAddress ?: ""
                    }
                }
            }
        } catch (_: Exception) {}
        return ""
    }

    private fun createChannel() {
        val nm = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        val ch = NotificationChannel(CHANNEL_ID, "Live speed", NotificationManager.IMPORTANCE_LOW)
        ch.setShowBadge(false)
        nm.createNotificationChannel(ch)
    }

    private fun buildNotification(text: String): Notification {
        val pi = PendingIntent.getActivity(
            this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notif)
            .setContentTitle("NetPulse")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(pi)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .build()
    }
}
