package com.jojo.listen.ui.library

import com.jojo.listen.core.InMemoryJoJoCoreClient
import com.jojo.listen.core.JoJoCoreException
import com.jojo.listen.core.SyncRoundOutcome
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The Library ledger: loading synced Clips, the Sync-now round outcome, and
 * error handling when no desktop can be reached.
 */
class LibraryViewModelTest {

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    @Test
    fun `loading lists the synced clips`() {
        val client = InMemoryJoJoCoreClient()
        val viewModel = LibraryViewModel(client)

        val state = viewModel.state.value
        assertFalse(state.loading)
        assertEquals(3, state.clips.size)
        assertEquals(InMemoryJoJoCoreClient.CAFE_TITLE, state.clips.first().title)
        assertNull(state.syncError)
    }

    @Test
    fun `sync now reports the quiet round summary`() {
        val client = InMemoryJoJoCoreClient()
        client.syncOutcome = { SyncRoundOutcome(peersFound = 1, clipsMerged = 2, clipsMirrored = 1) }
        val viewModel = LibraryViewModel(client)

        viewModel.syncNow()

        val state = viewModel.state.value
        assertFalse(state.syncing)
        assertEquals(SyncRoundOutcome(1, 2, 1), state.lastOutcome)
        assertNull(state.syncError)
    }

    @Test
    fun `sync failures land as errors, never crashes`() {
        val client = InMemoryJoJoCoreClient()
        client.syncOutcome = { throw JoJoCoreException("No desktop found on this WiFi.") }
        val viewModel = LibraryViewModel(client)

        viewModel.syncNow()

        val state = viewModel.state.value
        assertFalse(state.syncing)
        assertNotNull(state.syncError)
        assertTrue(state.syncError!!.contains("No desktop"))
        assertNull(state.lastOutcome)
        // The ledger itself is untouched by the failed round.
        assertEquals(3, state.clips.size)
    }

    @Test
    fun `consuming the outcome clears it for the next round`() {
        val client = InMemoryJoJoCoreClient()
        val viewModel = LibraryViewModel(client)
        viewModel.syncNow()
        assertEquals(1, viewModel.state.value.lastOutcome?.peersFound)

        viewModel.consumeOutcome()
        viewModel.consumeError()

        assertNull(viewModel.state.value.lastOutcome)
        assertNull(viewModel.state.value.syncError)
    }
}
