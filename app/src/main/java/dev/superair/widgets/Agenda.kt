package dev.superair.widgets

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.CalendarContract
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import dev.superair.glasses.Home
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.Executors

/**
 * Today and this month, from the phone's calendars, for the Calendar widget: TheHud's agenda.
 * Read while a calendar is on the desk, again each minute and whenever a calendar changes.
 */
object Agenda {
    data class Entry(
        val title: String,
        /** "10:30", or "ALL DAY". */
        val time: String,
        val endTime: String,
        val startMinute: Int,
        val endMinute: Int,
        val allDay: Boolean,
        val location: String,
        /** Which of a few marks it gets, by its calendar. */
        val tint: Int,
    )

    data class Day(val number: Int, val inMonth: Boolean, val isToday: Boolean, val titles: List<String>, val more: Int)

    data class State(
        val hasAccess: Boolean = true,
        /** "MONDAY · 16 NOVEMBER". */
        val dayTitle: String = "",
        /** Today, all-day first, then by start. */
        val today: List<Entry> = emptyList(),
        /** Minutes since midnight, for the timeline's now line. */
        val nowMinute: Int = 0,
        /** What comes next (or is on now), and how soon: "IN 25 MIN", "NOW", "AT 18:40". */
        val next: Entry? = null,
        val nextIn: String = "",
        val later: List<Entry> = emptyList(),
        /** "NOVEMBER 2026". */
        val monthTitle: String = "",
        /** "MON" … "SUN", from the day the phone's week starts on. */
        val weekdays: List<String> = emptyList(),
        /** Whole weeks covering the month. */
        val days: List<Day> = emptyList(),
    )

    var state by mutableStateOf(State())
        internal set

    private lateinit var app: Context
    private var users = 0
    private val main = Handler(Looper.getMainLooper())
    private val work = Executors.newSingleThreadExecutor()
    private val tick = object : Runnable {
        override fun run() {
            refresh()
            main.postDelayed(this, 60_000L - System.currentTimeMillis() % 60_000L + 50)
        }
    }
    private val changed = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) = refresh()
    }

    fun use(context: Context) {
        if (Widgets.still) return
        app = context.applicationContext
        if (users++ > 0) return
        runCatching { app.contentResolver.registerContentObserver(CalendarContract.CONTENT_URI, true, changed) }
        main.post(tick)
    }

    fun release() {
        if (Widgets.still) return
        if (--users > 0) return
        users = 0
        main.removeCallbacks(tick)
        runCatching { app.contentResolver.unregisterContentObserver(changed) }
    }

    /** After the permission is answered. */
    fun refresh() {
        if (!::app.isInitialized) return
        work.execute {
            val next = runCatching { read() }.getOrElse { State(hasAccess = false) }
            main.post { state = next }
        }
    }

    private class Instance(val title: String, val begin: Long, val end: Long, val allDay: Boolean,
                           val location: String, val calendar: Long)

    private fun read(): State {
        if (app.checkSelfPermission(Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
            return State(hasAccess = false)
        }
        val now = System.currentTimeMillis()
        val cal = Calendar.getInstance()
        val dayStart = cal.apply { timeInMillis = now; set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0); set(Calendar.SECOND, 0); set(Calendar.MILLISECOND, 0) }.timeInMillis
        val dayEnd = Calendar.getInstance().apply { timeInMillis = dayStart; add(Calendar.DAY_OF_MONTH, 1) }.timeInMillis

        // The month's grid: from the start of the week holding the 1st to the end of the week
        // holding the last day.
        val first = Calendar.getInstance().apply { timeInMillis = dayStart; set(Calendar.DAY_OF_MONTH, 1) }
        val lead = (first.get(Calendar.DAY_OF_WEEK) - first.firstDayOfWeek + 7) % 7
        val gridStart = (first.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, -lead) }
        val inMonth = first.getActualMaximum(Calendar.DAY_OF_MONTH)
        val cells = ((lead + inMonth + 6) / 7) * 7
        val gridEnd = (gridStart.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, cells) }

        val instances = query(gridStart.timeInMillis, gridEnd.timeInMillis)
        val calendars = instances.map { it.calendar }.distinct().sorted()
        val tintOf = { id: Long -> calendars.indexOf(id).coerceAtLeast(0) }
        val clock = SimpleDateFormat(if (Home.clock24) "HH:mm" else "h:mm", Locale.getDefault())

        val today = instances.filter { it.begin < dayEnd && it.end > dayStart }.map {
            val start = ((it.begin - dayStart) / 60_000).toInt().coerceIn(0, 1440)
            val end = ((it.end - dayStart) / 60_000).toInt().coerceIn(0, 1440)
            Entry(it.title, if (it.allDay) "ALL DAY" else clock.format(it.begin), if (it.allDay) "" else clock.format(it.end),
                start, end, it.allDay, it.location, tintOf(it.calendar))
        }.sortedWith(compareBy({ !it.allDay }, { it.startMinute }))

        val nowMinute = ((now - dayStart) / 60_000).toInt()
        val timed = today.filter { !it.allDay && it.endMinute > nowMinute }
        val next = timed.firstOrNull()
        val nextIn = when {
            next == null -> ""
            next.startMinute <= nowMinute -> "NOW"
            next.startMinute - nowMinute < 60 -> "IN ${next.startMinute - nowMinute} MIN"
            else -> "AT ${next.time}"
        }

        val days = (0 until cells).map { i ->
            val c = (gridStart.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, i) }
            val start = c.timeInMillis
            val end = (c.clone() as Calendar).apply { add(Calendar.DAY_OF_MONTH, 1) }.timeInMillis
            val titles = instances.filter { it.begin < end && it.end > start }.sortedWith(compareBy({ !it.allDay }, { it.begin })).map { it.title }
            Day(c.get(Calendar.DAY_OF_MONTH), c.get(Calendar.MONTH) == first.get(Calendar.MONTH), start == dayStart,
                titles.take(3), (titles.size - 3).coerceAtLeast(0))
        }
        val weekdays = (0 until 7).map { i ->
            val c = Calendar.getInstance().apply { set(Calendar.DAY_OF_WEEK, (first.firstDayOfWeek - 1 + i) % 7 + 1) }
            SimpleDateFormat("EEE", Locale.getDefault()).format(c.time).uppercase().trimEnd('.')
        }
        return State(
            hasAccess = true,
            dayTitle = SimpleDateFormat("EEEE  ·  d MMMM", Locale.getDefault()).format(now).uppercase(),
            today = today,
            nowMinute = nowMinute,
            next = next,
            nextIn = nextIn,
            later = timed.drop(1).take(3),
            monthTitle = SimpleDateFormat("LLLL yyyy", Locale.getDefault()).format(now).uppercase(),
            weekdays = weekdays,
            days = days,
        )
    }

    private fun query(from: Long, to: Long): List<Instance> {
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().also {
            ContentUris.appendId(it, from)
            ContentUris.appendId(it, to)
        }.build()
        val columns = arrayOf(CalendarContract.Instances.TITLE, CalendarContract.Instances.BEGIN, CalendarContract.Instances.END,
            CalendarContract.Instances.ALL_DAY, CalendarContract.Instances.EVENT_LOCATION, CalendarContract.Instances.CALENDAR_ID)
        // Only calendars the owner shows, and nothing they declined.
        val where = "${CalendarContract.Instances.VISIBLE} = 1 AND ${CalendarContract.Instances.SELF_ATTENDEE_STATUS} != " +
            "${CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED}"
        val out = ArrayList<Instance>()
        val local = TimeZone.getDefault()
        app.contentResolver.query(uri, columns, where, null, "${CalendarContract.Instances.BEGIN} ASC")?.use { c ->
            while (c.moveToNext()) {
                val allDay = c.getInt(3) == 1
                var begin = c.getLong(1)
                var end = c.getLong(2)
                // All-day events are kept at midnight in UTC: moved to the same dates here.
                if (allDay) {
                    begin -= local.getOffset(begin)
                    end -= local.getOffset(end)
                }
                out += Instance(c.getString(0).orEmpty().ifBlank { "(No title)" }, begin, end, allDay, c.getString(4).orEmpty(), c.getLong(5))
            }
        }
        return out
    }
}
