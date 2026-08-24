package com.zavads.netpulse

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.DashPathEffect
import android.graphics.Paint
import android.graphics.Path
import android.util.AttributeSet
import android.view.View

/** Simple dual-line (down/up) rate chart, same visual language as the desktop apps. */
class ChartView(context: Context, attrs: AttributeSet?) : View(context, attrs) {

    var range = "m5" // m5 | h1 | h24

    private val downColor = Color.parseColor("#4C9AFF")
    private val upColor = Color.parseColor("#57C26B")
    private val gridColor = Color.parseColor("#333A44")
    private val subColor = Color.parseColor("#9AA1AB")

    private val linePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 2.5f
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
    private val gridPaint = Paint().apply {
        color = gridColor; strokeWidth = 1f
        pathEffect = DashPathEffect(floatArrayOf(8f, 8f), 0f)
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = subColor; textSize = 24f
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        val now = System.currentTimeMillis()
        data class P(val t: Long, val rx: Double, val tx: Double)

        val pts = ArrayList<P>()
        synchronized(Store) {
            if (range == "h24") {
                val byMin = HashMap<Long, Bucket>()
                for (b in Store.minutes) byMin[b.t] = b
                var start = now - 86400_000
                if (Store.minutes.isNotEmpty()) start = maxOf(start, Store.minutes[0].t)
                var t = Store.minuteStart(start)
                while (t < now) {
                    val b = byMin[t]
                    pts.add(P(t, (b?.rx ?: 0.0) / 60, (b?.tx ?: 0.0) / 60))
                    t += 60000
                }
            } else {
                val span = if (range == "m5") 300_000L else 3600_000L
                for (s in Store.seconds) {
                    if (now - s.t <= span) pts.add(P(s.t, s.rx / s.dur, s.tx / s.dur))
                }
            }
        }
        if (pts.size < 2) {
            canvas.drawText("Collecting data…", 20f, height / 2f, textPaint)
            return
        }

        val axisW = 150f
        val w = width - axisW
        val h = height.toFloat()
        var maxV = 1024.0
        for (p in pts) maxV = maxOf(maxV, p.rx, p.tx)
        maxV *= 1.15

        val t0 = pts.first().t
        val t1 = pts.last().t
        fun x(t: Long) = (t - t0).toFloat() / (t1 - t0).toFloat() * w
        fun y(v: Double) = (h - 16f - (v / maxV * (h - 40f))).toFloat()

        for (i in 1..3) {
            val v = maxV * i / 4
            val yy = y(v)
            canvas.drawLine(0f, yy, w, yy, gridPaint)
            canvas.drawText(Store.fmtSpeed(v), w + 8f, yy + 8f, textPaint)
        }

        fun drawSeries(get: (P) -> Double, color: Int, fill: Boolean) {
            val path = Path()
            pts.forEachIndexed { i, p ->
                val xx = x(p.t); val yy = y(get(p))
                if (i == 0) path.moveTo(xx, yy) else path.lineTo(xx, yy)
            }
            linePaint.color = color
            canvas.drawPath(path, linePaint)
            if (fill) {
                val fp = Path(path)
                fp.lineTo(x(t1), y(0.0)); fp.lineTo(x(t0), y(0.0)); fp.close()
                fillPaint.color = (color and 0x00FFFFFF) or 0x22000000
                canvas.drawPath(fp, fillPaint)
            }
        }
        drawSeries({ it.rx }, downColor, true)
        drawSeries({ it.tx }, upColor, false)
    }
}
