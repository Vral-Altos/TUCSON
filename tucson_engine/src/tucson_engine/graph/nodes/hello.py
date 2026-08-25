from tucson_engine.graph.state import HelloState


def hello(state: HelloState) -> dict:
    """Step 1 placeholder node — proves graph execution + checkpointed state.

    `turn` incrementing across invocations on the same thread_id is the
    actual proof that the Firestore checkpointer round-trips state, not
    the greeting text itself.
    """
    turn = state.get("turn", 0) + 1
    return {
        "reply": f"TUCSON skeleton alive. Turn {turn}. You said: {state['message']!r}",
        "turn": turn,
    }
