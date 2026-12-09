package dev.superair

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Dragging or sizing a panel over another pushes that one aside, and lets it back after. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class MakeRoomTest {
    private fun panel(place: Place) = PanelState(AppEntry("A", "a", "a"), place).also { Air.panels.add(it) }

    @After fun clear() = Air.panels.clear()

    @Test fun movedOntoAnotherPushesItToTheNearestFreeCells() {
        val a = panel(Place(0, 0, 2, 3))
        val b = panel(Place(2, 0, 2, 3))
        Air.place(a, Place(2, 0, 2, 3))
        assertEquals(Place(2, 0, 2, 3), a.place)
        // Left and right of it are both two columns away; the nearer to the top-left wins.
        assertEquals(Place(0, 0, 2, 3), b.place)
    }

    @Test fun aPanelPassedOverGoesBack() {
        val a = panel(Place(0, 0, 1, 1))
        val b = panel(Place(1, 0, 1, 1))
        Air.place(a, Place(1, 0, 1, 1))
        assertEquals(Place(0, 0, 1, 1), b.place)
        Air.place(a, Place(2, 0, 1, 1))
        assertEquals(Place(1, 0, 1, 1), b.place)
    }

    @Test fun sizingOverAnotherPushesIt() {
        val a = panel(Place(0, 0, 2, 2))
        val b = panel(Place(2, 0, 2, 2))
        Air.resizeTo(a, 3, 2)
        assertEquals(Place(3, 0, 2, 2), b.place)
    }

    @Test fun noRoomLeavesItWhereItIs() {
        val a = panel(Place(0, 0, 2, 3))
        val b = panel(Place(2, 0, 2, 3))
        val c = panel(Place(4, 0, 2, 3))
        Air.place(a, Place(2, 0, 2, 3))
        // b fits where a was.
        assertEquals(Place(0, 0, 2, 3), b.place)
        Air.resizeTo(a, 4, 3)
        // Four columns from column 2 cover c too, and the desk has no room left for it.
        assertEquals(Place(4, 0, 2, 3), c.place)
    }
}
