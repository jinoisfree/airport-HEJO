"""Server GUI capability used when selecting an execution location."""


def available() -> bool:
    # No backend owns a per-job display, input channel and verified teardown.
    # Inherited display endpoints can refer to the user's active desktop.
    return False
