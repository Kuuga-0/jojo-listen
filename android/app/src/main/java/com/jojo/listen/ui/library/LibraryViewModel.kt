package com.jojo.listen.ui.library

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.jojo.listen.core.ClipSummary
import com.jojo.listen.core.JoJoCoreClient
import com.jojo.listen.core.SyncRoundOutcome
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * The Library ledger state: synced Clips (ADR-0003 — this device Mirrors the
 * desktop's small library), one Sync-now action with its quiet round
 * summary, and nothing else. No gamification, no dashboards: a ledger.
 */
data class LibraryUiState(
    val clips: List<ClipSummary> = emptyList(),
    val loading: Boolean = true,
    /** Sync now in flight — the button swaps to a quiet spinner. */
    val syncing: Boolean = false,
    /** The last round's quiet summary, shown once as a toast. */
    val lastOutcome: SyncRoundOutcome? = null,
    /** Set when the last sync round failed to find or reach a peer. */
    val syncError: String? = null,
)

class LibraryViewModel(private val client: JoJoCoreClient) : ViewModel() {

    private val _state = MutableStateFlow(LibraryUiState())
    val state: StateFlow<LibraryUiState> = _state.asStateFlow()

    init {
        refresh()
    }

    /** (Re)load the ledger from the core. */
    fun refresh() {
        viewModelScope.launch {
            try {
                val clips = client.listClips()
                _state.update { it.copy(clips = clips, loading = false) }
            } catch (error: Exception) {
                _state.update {
                    it.copy(loading = false, syncError = error.message ?: "Could not read the library.")
                }
            }
        }
    }

    /**
     * One LAN sync round: mDNS discovery, then field-level Merge + Mirror
     * (ADR-0003). The summary lands in [LibraryUiState.lastOutcome] for the
     * quiet toast; failures land in [LibraryUiState.syncError].
     */
    fun syncNow() {
        if (_state.value.syncing) return
        viewModelScope.launch {
            _state.update { it.copy(syncing = true, syncError = null, lastOutcome = null) }
            try {
                val outcome = client.syncNow()
                val clips = client.listClips()
                _state.update {
                    it.copy(syncing = false, lastOutcome = outcome, clips = clips)
                }
            } catch (error: Exception) {
                _state.update {
                    it.copy(syncing = false, syncError = error.message ?: "Sync failed.")
                }
            }
        }
    }

    /** The toast has been shown; drop the one-shot summary. */
    fun consumeOutcome() {
        _state.update { it.copy(lastOutcome = null) }
    }

    fun consumeError() {
        _state.update { it.copy(syncError = null) }
    }
}
