# Native subtitles are hybrid: real file when present, LLM-generated otherwise

100LS Step 2 needs a **Native** (learner's-language) subtitle view, but in the
real world a Clip often ships with only a **Target**-language subtitle file. We
decided a Clip may carry up to two real subtitle tracks (one Native, one Target),
and when only a Target track exists the Native view is **LLM-generated per line
and cached** (reusing the existing `llm_cache` table and `analyze_sentence`
pipeline) — so every Clip has a Native view regardless of what files were
available.

Why: requiring two real files would block Step 2 for most clips; a pure-LLM Native
view would throw away accurate human subtitles when they exist and force a network
dependency on every clip. The hybrid keeps real subtitles authoritative and uses
the LLM only as a gap-filler. This shapes the data model (per-track language tag +
a "generated" provenance flag) and couples Native rendering to the LLM/cache, so
it is recorded here.

_Considered options:_ real dual-file only (rejected: most clips lack a native
sub); native view always LLM (rejected: discards accurate subs, network/token
cost, offline-broken).
